#!/usr/bin/perl
use strict;
use warnings;
use IO::Socket::INET;
use IO::Select;
use Fcntl qw(:DEFAULT :flock);
use POSIX qw(strftime uname);
use Encode qw(encode decode FB_CROAK);

# ponytail: A4/cassette 1 and <=100 pages, <=20 MiB. Validate other paper sources before extending.
my $socket;my $activeJob;my $faultElapsed=0;
sub active_time {return time-$faultElapsed;}
my $stationHost;my $stationPort=9100;my $metadataSupported=0;my $recoverySupported=0;my $resumeBase=0;
my @completedSheets=(0);my $lastCompleted=-1;
my $cache = '/Library/Application Support/ESP32Printer';
my $pending = "$cache/pending.txt";
# Cloud token is a client-scoped credential exported by server, never ESP token.
# ponytail: fallback only before LAN connect; cross-route recovery needs confirmed server/ESP admission.
my $stationId;
sub enrollment_request {
    my ($url,$body,$lan)=@_;require File::Temp;require JSON::PP;
    my ($f,$path)=File::Temp::tempfile('esp-enroll-XXXX',TMPDIR=>1,UNLINK=>1);chmod(0600,$path);
    print $f JSON::PP::encode_json($body);close($f);
    my @args=('/usr/bin/curl','--silent','--fail','--connect-timeout','3','--max-time','20','--max-filesize','8192','--header','Content-Type: application/json','--data-binary',"\@$path");
    push @args,$lan?('--noproxy','*','--header','X-ESP32-Enrollment: 1'):('--proto','=https');
    open(my $c,'-|',@args,$url) or die "Enrollment unavailable\n";
    my $raw='';while(length($raw)<=8192){my $n=read($c,my $part,4096);last unless $n;$raw.=$part;}
    my $ok=close($c);unlink($path);die "Enrollment unavailable\n" unless $ok&&length($raw)<=8192;
    my $r=eval{JSON::PP::decode_json($raw)};die "Invalid enrollment response\n" unless ref($r) eq 'HASH';return $r;
}
sub enroll {
    my ($host,$id,$remote)=@_;require JSON::PP;require Digest::SHA;
    die "Invalid enrollment destination\n" unless $host=~/\A(?:[0-9]{1,3}\.){3}[0-9]{1,3}\z/&&!grep{$_>255}split(/\./,$host);
    die "Invalid station\n" unless $id=~/\Aesp32-[0-9a-f]{12}\z/;
    die "Enrollment requires root\n" if $>;
    $stationId=$id;$cache.="/$id";return if cloud_config();
    my $record="$cache/enrollment.json";my $e;
    if(-e $record){open(my $f,'<',$record) or die "Cannot read enrollment\n";$e=eval{JSON::PP::decode_json(do{local $/;<$f>})};close($f);}
    else{
      open(my $random,'<','/dev/urandom') or die "No secure randomness\n";my $bytes='';read($random,$bytes,48)==48 or die "No secure randomness\n";close($random);
      $e={client_id=>unpack('H*',substr($bytes,0,16)),verifier=>unpack('H*',substr($bytes,16))};
      sysopen(my $f,$record,O_WRONLY|O_CREAT|O_EXCL,0600) or die "Cannot save enrollment\n";print $f JSON::PP::encode_json($e) or die "Cannot save enrollment\n";close($f) or die "Cannot save enrollment\n";
    }
    die "Invalid enrollment record\n" unless $e&&($e->{client_id}//'')=~/\A[0-9a-f]{32}\z/&&($e->{verifier}//'')=~/\A[0-9a-f]{64}\z/;
    my $c;
    if($remote){
      $c=enrollment_request('https://quanly.lophocbinhminh.com/api/print/v1/client/install/enroll',
        {schema=>1,station_id=>$id,client_id=>$e->{client_id},verifier=>$e->{verifier},client_os=>($^O eq 'darwin'?'macos':'linux'),name=>'Printer computer'},0);
    }else{
    my $challenge=Digest::SHA::sha256_hex($e->{verifier});
    my $body={schema=>1,client_id=>$e->{client_id},challenge=>$challenge,client_os=>($^O eq 'darwin'?'macos':'linux'),name=>'LAN computer'};
    my $r;for(1..12){$r=enrollment_request("http://$host/setup/enroll",$body,1);last if $r->{ticket};sleep 1;}
    die "Enrollment identity mismatch\n" unless ($r->{schema}//0)==1&&($r->{station_id}//'') eq $id&&($r->{client_id}//'') eq $e->{client_id}&&($r->{challenge}//'') eq $challenge&&($r->{ticket}//'')=~/\A[A-Za-z0-9_-]{32,128}\z/;
    $c=enrollment_request('https://quanly.lophocbinhminh.com/api/print/v1/client/enroll',{schema=>1,station_id=>$id,client_id=>$e->{client_id},ticket=>$r->{ticket},verifier=>$e->{verifier}},0);
    }
    die "Invalid cloud enrollment\n" unless ($c->{schema}//0)==1&&($c->{station_id}//'') eq $id&&($c->{client_id}//'') eq $e->{client_id}&&($c->{token}//'')=~/\A[A-Za-z0-9_-]{32,256}\z/;
    sysopen(my $f,"$cache/cloud.json.new",O_WRONLY|O_CREAT|O_EXCL,0600) or die "Cannot save cloud credential\n";
    print $f JSON::PP::encode_json({schema=>1,station_id=>$id,token=>$c->{token}}) or die "Cannot save cloud credential\n";close($f) or die "Cannot save cloud credential\n";
    rename("$cache/cloud.json.new","$cache/cloud.json") or die "Cannot save cloud credential\n";
    print "Cloud fallback enabled; rendering stays on this computer.\n";
}
sub cloud_config {
    my $path="$cache/cloud.json";return unless -e $path;
    require JSON::PP;open(my $f,'<',$path) or fail('Cannot read cloud configuration');
    my $raw=do{local $/;<$f>};close($f);fail('Cloud configuration too large') if length($raw)>4096;
    my $c=eval {JSON::PP::decode_json($raw)};
    fail('Invalid cloud configuration') unless $c && ($c->{schema}//0)==1 &&
      ($c->{station_id}//'') eq ($stationId//'') && ($c->{token}//'') =~ /\A[A-Za-z0-9_-]{32,256}\z/;
    return $c;
}
sub cloud_request {
    my ($c,$method,$path,$body,$hash,$title,$quick)=@_;
    require File::Temp;require JSON::PP;
    my ($cfg,$name)=File::Temp::tempfile('esp-cloud-XXXX',TMPDIR=>1,UNLINK=>1);chmod(0600,$name);
    print $cfg qq(url = "https://quanly.lophocbinhminh.com/api/print/v1/client/stations/$stationId/$path"\n);
    print $cfg qq(header = "Authorization: Bearer $c->{token}"\nrequest = "$method"\n);
    print $cfg "silent\nshow-error\nproto = \"=https\"\nconnect-timeout = 5\nmax-time = 120\nmax-filesize = 65536\nretry = 2\nretry-delay = 2\nretry-max-time = 180\nwrite-out = \"\\n%{http_code}\"\n";
    print $cfg "connect-timeout = 3\nmax-time = 8\nretry = 0\n" if $quick;
    if(defined $body){
      require MIME::Base64;
      print $cfg qq(header = "Content-Type: application/vnd.esp32.espjob"\nheader = "X-Content-SHA256: $hash"\n);
      my $text=eval{decode('UTF-8',$title,FB_CROAK)};$text='' if $@;chop($text) while length(encode('UTF-8',$text))>384;
      my $name=MIME::Base64::encode_base64(encode('UTF-8',$text),'');
      print $cfg qq(header = "X-Print-Title-Base64: $name"\nheader = "X-Print-Client-OS: macos"\ndata-binary = "\@$body"\n);
    }
    close($cfg);
    open(my $curl,'-|','/usr/bin/curl','--config',$name) or fail('Cloud request failed');
    my $raw='';while(length($raw)<=65536){my $n=read($curl,my $part,4096);last unless $n;$raw.=$part;}
    my $ok=close($curl);unlink($name);my $code=$raw=~s/\n([0-9]{3})\z//?$1:0;
    fail("Cloud HTTP $code") if $code>=300;
    fail('Cloud request failed; retained receipt, retry same job only') unless $ok && $code && length($raw)<=65536;
    my $r=eval {JSON::PP::decode_json($raw)};fail('Invalid cloud response') unless ref($r) eq 'HASH';return $r;
}
sub cloud_prepare {
    my ($pages,$copies,$duplex,$collate)=@_;
    fail('Cloud copies/pages limit') unless $copies>=1&&$copies<=99&&@$pages>=1&&@$pages<=100;
    my $data=pack('a8vvCCv',"ESPJOB1\n",scalar(@$pages),$copies,$duplex,$collate,0);my $count=0;
    for my $p (@$pages){
      my ($params,$bands)=@$p;fail('Invalid cloud page') unless length($params)==64 && @$bands && @$bands<=4096;
      my ($w,$h)=unpack('x34vv',$params);my $shift=ord(substr($params,17,1));
      fail('Cloud requires A4 600 dpi') unless ($w>>($shift&15))==2480&&($h>>($shift>>4))==3507;
      substr($params,40,1,chr(1)); # Same cassette normalization as LAN engine.
      $data.=$params.pack('V',scalar(@$bands));
      for my $band (@$bands){fail('Invalid cloud band') unless length($band);$data.=pack('V',length($band)).$band;}
      $count+=@$bands;fail('Not resent: one sheet exceeds cloud 4096 bands / 4 MiB') if $count>4096||length($data)>4*1024*1024;
    }
    return $data;
}
# ESP holds one artifact in PSRAM (<=4096 bands, 4 MiB). Larger jobs go as
# consecutive cloud jobs of whole sheets, so duplex pairs stay together; collated
# copies repeat all parts per copy. Returns [id,hash,\data]; one part keeps the
# unsplit identity.
sub cloud_parts {
    my ($pages,$copies,$duplex,$collate)=@_;require Digest::SHA;
    my $step=$duplex>1?2:1;my @chunks;my ($bands,$bytes)=(0,16);
    for(my $i=0;$i<@$pages;$i+=$step){
      my $end=$i+$step-1;$end=$#$pages if $end>$#$pages;my @sheet=@$pages[$i..$end];
      my ($b,$n)=(0,0);for(@sheet){$b+=@{$_->[1]};$n+=68;$n+=4+length for @{$_->[1]};}
      if(!@chunks||$bands+$b>4096||$bytes+$n>4*1024*1024){push @chunks,[];($bands,$bytes)=(0,16);}
      push @{$chunks[-1]},@sheet;$bands+=$b;$bytes+=$n;
    }
    my $repeat=@chunks>1&&$collate&&$copies>1;
    my @data=map{cloud_prepare($_,$repeat?1:$copies,$duplex,$collate)}@chunks;my @hash=map{Digest::SHA::sha256_hex($_)}@data;
    my @order=$repeat?((0..$#chunks)x$copies):(0..$#chunks);my $k=0;
    return map{my @part=@order>1?('part',$k++):();['client-'.substr(Digest::SHA::sha256_hex(join("\0",$stationId,$ARGV[0],$hash[$_],@part)),0,48),$hash[$_],\$data[$_]]}@order;
}
sub cloud_was_selected {
    my ($pages,$copies,$duplex,$collate)=@_;
    while(-e "$cache/cloud-job.json"){
      # The receipt's own CUPS job resumes the same idempotent upload.
      my $r=read_receipt("$cache/cloud-job.json");
      if($r && ($r->{spool_id}//'') eq $ARGV[0] && eval{cloud_config()}){return 1 if grep{$_->[0] eq $r->{id}}eval{cloud_parts($pages,$copies,$duplex,$collate)};}
      my $state=reconcile_cloud();last unless -e "$cache/cloud-job.json";
      print STDERR "INFO: Waiting for previous cloud job (server: ".($state||'unknown')."); this job starts after it ends, nothing resent\n";
      sleep 10;
    }
    if(my $state=cloud_ended_retry($pages,$copies,$duplex,$collate)){fail("Not resent: CUPS job $ARGV[0] already ended on server ($state)");}
    return 0 unless -e "$cache/cloud-completed.json";
    require JSON::PP;open(my $f,'<',"$cache/cloud-completed.json") or fail('Cannot read completed cloud receipt');
    my $r=eval {JSON::PP::decode_json(do{local $/;<$f>})};close($f);fail('Invalid completed cloud receipt') unless $r;
    return 0 unless ($r->{spool_id}//'') eq $ARGV[0];
    return scalar grep{$_->[0] eq ($r->{id}//'')}cloud_parts($pages,$copies,$duplex,$collate);
}
sub read_receipt {
    my ($path)=@_;require JSON::PP;return unless -f $path && -s $path<=4096;
    open(my $f,'<',$path) or return;my $r=eval{JSON::PP::decode_json(do{local $/;<$f>})};close($f);
    return ref($r) eq 'HASH' && ($r->{id}//'')=~/\Aclient-[0-9a-f]{48}\z/ && ($r->{sha256}//'')=~/\A[0-9a-f]{64}\z/ ? $r : undef;
}
sub archive_receipt {
    my ($r,$state)=@_;my $spool=(($r->{spool_id}//'')=~/\A([0-9]+)\z/)?$1:0;
    my $dest=$state eq 'completed'?"$cache/cloud-completed.json":"$cache/cloud-$state-$spool-".time."-$$.json";
    rename("$cache/cloud-job.json",$dest) or return 0;
    print STDERR "INFO: Cloud receipt ".($r->{id}//'(unreadable)')." archived as $state; never resent\n";return 1;
}
# Receipt of an earlier job: the server decides. Ended (completed/failed/cancelled/
# uncertain, 404/410 gone, or no credential/identity to ask) archives it; queued/
# printing and auth/network/identity doubt keep it. Returns server state or ''.
sub reconcile_cloud {
    return 'none' unless -e "$cache/cloud-job.json";
    # The receipt is synced before PUT: unreadable means no upload identity exists.
    my $r=read_receipt("$cache/cloud-job.json");return archive_receipt({},'invalid')?'invalid':'' unless $r;
    my $c=eval{cloud_config()};return archive_receipt($r,'unverifiable')?'unverifiable':'' unless $c;
    my $v=eval{cloud_request($c,'GET',"jobs/$r->{id}",undef,undef,undef,1)};
    return '' unless $v || $@=~/^Cloud HTTP (?:404|410)\b/;
    return '' if $v && !(($v->{schema}//0)==1 && ($v->{station_id}//'') eq $stationId && ($v->{client_job_id}//'') eq $r->{id} && ($v->{sha256}//'') eq $r->{sha256});
    my $state=$v?($v->{state}//''):'missing';
    return $state unless $state=~/\A(?:completed|failed|cancelled|uncertain|missing)\z/;
    return archive_receipt($r,$state)?$state:'';
}
# A CUPS retry of a job whose receipt was archived unfinished is never resent.
sub cloud_ended_retry {
    my ($pages,$copies,$duplex,$collate)=@_;my $spool=$ARGV[0]//'';return unless $spool=~/\A[0-9]+\z/;
    opendir(my $d,$cache) or return;my @old=grep{/\Acloud-[a-z]+-\Q$spool\E(?:-[0-9]+-[0-9]+)?\.json\z/}readdir($d);closedir($d);
    return unless @old;my %ids=map{$_->[0]=>1}eval{cloud_parts($pages,$copies,$duplex,$collate)};return unless %ids;
    for my $name(@old){my $r=read_receipt("$cache/$name");return $1 if $r && $ids{$r->{id}} && $name=~/\Acloud-([a-z]+)-/;}
    return;
}
# Network/server/auth trouble retries the same idempotent request; it never stops
# the queue. Permanent rejection archives the receipt and ends the job, not resent.
sub cloud_retry {
    my ($c,$method,$id,$body,$hash)=@_;
    while(1){
      my $r=eval{cloud_request($c,$method,"jobs/$id",$body,$hash,$ARGV[2])};return $r if $r;my $error=$@;
      if($error=~/^Cloud HTTP (409|410|413|415|422|404)\b/ && !($1==404 && $method eq 'PUT')){
        my $code=$1;archive_receipt(read_receipt("$cache/cloud-job.json")||{},$code==404||$code==410?'missing':'rejected');
        fail("Not resent: server answered HTTP $code for cloud job");
      }
      $error=~s/\s+\z//;print STDERR "INFO: Cloud unavailable ($error); retrying the same job in 15 s, nothing resent twice\n";sleep 15;
    }
}
sub cloud_print {
    my ($c,$pages,$copies,$duplex,$collate,$raw)=@_;
    require Digest::SHA;require JSON::PP;
    my @parts=cloud_parts($pages,$copies,$duplex,$collate);
    my $receipt="$cache/cloud-job.json";my $start=0;
    # One part at a time: the open receipt, else the completed one, names where to resume.
    if(-e $receipt){
      my $r=read_receipt($receipt);($start)=grep{$r&&$parts[$_][0] eq $r->{id}&&$parts[$_][1] eq $r->{sha256}}0..$#parts;
      fail('Unresolved different cloud job; inspect cloud-job.json') unless defined $start;
    }elsif(my $done=read_receipt("$cache/cloud-completed.json")){($start)=map{$_+1}grep{$parts[$_][0] eq $done->{id}}0..$#parts;$start//=0;}
    for my $i($start..$#parts){
      my ($id,$hash,$data)=@{$parts[$i]};my $part=@parts>1?' part '.($i+1).'/'.@parts:'';
      local $ARGV[2]=$ARGV[2].($part?' ('.($i+1).'/'.@parts.')':'');
      if(!-e $receipt){
        sysopen(my $f,$receipt,O_WRONLY|O_CREAT|O_EXCL,0600) or fail('Cannot persist cloud receipt');
        print $f JSON::PP::encode_json({id=>$id,sha256=>$hash,spool_id=>$ARGV[0]}) or fail('Cannot write cloud receipt');require IO::Handle;$f->flush() or fail('Cannot flush cloud receipt');$f->sync() or fail('Cannot sync cloud receipt');close($f) or fail('Cannot save cloud receipt');
      }
      require File::Temp;my ($f,$path)=File::Temp::tempfile('esp-job-XXXX',TMPDIR=>1,UNLINK=>1);binmode($f);print $f $$data or fail('Cannot write cloud artifact');close($f) or fail('Cannot save cloud artifact');
      my $r=cloud_retry($c,'PUT',$id,$path,$hash);unlink($path);
      while(1){
        my $state=$r->{state}//'';
        $state='mismatch' unless ($r->{schema}//0)==1&&($r->{station_id}//'') eq $stationId&&($r->{client_job_id}//'') eq $id&&($r->{sha256}//'') eq $hash;
        $state='invalid' unless $state =~ /\A(?:queued|claimed|downloading|printing|waiting_printer|paused|uncertain|completed|failed|cancelled|mismatch)\z/;
        print STDERR "INFO: Cloud$part $state; progress from ESP only\n";
        if($state eq 'completed'){rename($receipt,"$cache/cloud-completed.json") or fail('Cannot archive cloud receipt');last;}
        if($state=~/\A(?:failed|cancelled|uncertain|mismatch|invalid)\z/){archive_receipt(read_receipt($receipt)||{},$state);fail("Not resent: cloud job$part $state on server");}
        sleep 2;$r=cloud_retry($c,'GET',$id);
      }
    }
}
sub packet { return pack('vv', $_[0], length($_[1] // '') + 4) . ($_[1] // ''); }
sub fail { die "$_[0]\n"; }
sub write_all {
    my ($data) = @_;
    while (length $data) {
        fail('TCP write timeout') unless IO::Select->new($socket)->can_write(70);
        my $n = syswrite($socket, $data);
        fail('TCP write failed; do not resend blindly') unless $n;
        substr($data, 0, $n, '');
    }
}
sub read_exact {
    my ($size) = @_;
    my $data = '';
    while (length($data) < $size) {
        fail('TCP read timeout; result uncertain') unless IO::Select->new($socket)->can_read(70);
        my $n = sysread($socket, my $part, $size - length($data));
        fail('TCP closed; result uncertain') unless $n;
        $data .= $part;
    }
    return $data;
}
sub command {
    my ($op, $data, $reply) = @_;
    write_all(packet($op, $data));
    return '' if defined($reply) && !$reply;
    my ($actual, $length) = unpack('vv', read_exact(4));
    fail('Invalid CAPT reply') unless $actual == $op && $length >= 4 && $length <= 4096;
    return read_exact($length - 4);
}
sub ack {
    my ($op, $data) = @_;
    my $result = command($op, $data);
    fail(sprintf('Printer rejected %04X: %s', $op, unpack('H*', $result)))
        unless length($result) >= 2 && !(ord(substr($result, 0, 1)) & 128);
    return $result;
}
sub status {
    my $faultStart;
    while(1){
    my $s = ack(0xA0A8);
    fail('Truncated extended status') unless length($s) >= 36;
    my $flags=unpack('x12v',$s);
    my @conditions=(['media-jam-error', $flags&0x100],['cover-open-error',$flags&0x4000],
      ['marker-supply-low-warning',$flags&0x2000],['media-empty-error',unpack('x8v',$s)&0x4000],
      ['other-error',ord(substr($s,2,1))&8]);
    for my $c (@conditions){print STDERR 'STATE: ',($c->[1]?'+':'-'),$c->[0],"\n";}
    if(ord(substr($s,2,1))&8){
      my $service=ack(0xA2A2);
      if(length($service)>=8 && ord(substr($service,1,1))){
        my ($code,$sub)=unpack('x4vv',$service);
        print STDERR sprintf("ERROR: Canon service E%03X %04X\n",$code,$sub);
      }

    }
    my @c=unpack('x14v4',$s);
    if($c[3]!=$lastCompleted && @completedSheets>1){
      my $total=$#completedSheets;my $done=$resumeBase+$c[3]>$total?$total:$resumeBase+$c[3];
      print STDERR 'ATTR: job-media-progress=',int(100*$done/$total),"\n";
      print STDERR "PAGE: total $completedSheets[$done]\n";
      $lastCompleted=$c[3];
    }
    print STDERR "INFO: Printer completed $c[3] image(s)\n" unless $flags&(0x100|0x4000);
    if((ord(substr($s,2,1))&8)||($flags&(0x100|0x4000))||(unpack('x8v',$s)&0x4000)){
      $faultStart//=time;
      my $control=control_snapshot($activeJob);
      fail('Operator cancelled submission; buffered sheets may still print.') if ($control->{job_control}{request}//'') eq 'cancel_requested';
      select(undef,undef,undef,0.25);next;
    }
    $faultElapsed+=time-$faultStart if defined $faultStart;
    return @c;
    }
}
sub info {
    my ($id, $stage, $page) = @_;
    my @t = localtime;
    my $data = "\0" x 72;
    substr($data, 4, 4, pack('V', $page));
    substr($data, 16, 16, pack('CCvvvvCCCCCC', $stage, 1, $id, 65116, 65116,
        $t[5] + 1900, $t[4], $t[3], $t[2], $t[1], $t[0], 1));
    return $data;
}
sub pages {
    my ($job) = @_;
    fail('Unknown Canon wrapper') unless substr($job, 0, length('dBMpM`obED|~|000ccp0')) eq 'dBMpM`obED|~|000ccp0';
    my $p = index($job, pack('vv', 0xD0A0, 44));
    fail('Missing page') if $p < 0;
    my @pages;
    my $next = sub {
        fail('Truncated packet') if $p + 4 > length($job);
        my ($op, $n) = unpack('vv', substr($job, $p, 4));
        my $h = 4;
        if ($op == 0x8200) {
            fail('Truncated raster') if $p + 8 > length($job);
            $n = unpack('V', substr($job, $p + 4, 4)); $h = 8;
        }
        fail('Invalid packet length') if $n < $h || $p + $n > length($job);
        my $data = substr($job, $p + $h, $n - $h);
        $p += $n;
        return ($op, $data);
    };
    while (1) {
        my (@ops, @bands);
        my $parameters = '';
        while (1) {
            my ($op, $data) = $next->();
            push @ops, $op;
            if (($op >> 8) == 0xD0) { $parameters .= packet($op, $data); }
            elsif ($op == 0x8200) { push @bands, $data; }
            elsif ($op != 0xC0A4) { fail('Unexpected page command'); }
            last if $op == 0xD0A2;
        }
        fail('Invalid page sequence') unless @bands && @ops == @bands + 5 &&
            join(',', @ops[0..2]) eq join(',', 0xD0A0, 0xD0A4, 0xD0A1) &&
            join(',', @ops[-2..-1]) eq join(',', 0xC0A4, 0xD0A2) &&
            !grep { $_ != 0x8200 } @ops[3..$#ops-2];
        fail('Expected LBP3300 A4') unless substr($parameters, 0, 4) eq pack('vv', 0xD0A0, 44) &&
            substr($parameters, 6, 3) eq "\x94\x2a\x02";
        my ($op, $data) = $next->();
        fail('Missing page trailer') unless $op == 4 && length($data) == 4;
        push @pages, [$parameters, \@bands];
        fail('Maximum 100 pages') if @pages > 100;
        ($op, $data) = $next->();
        return @pages if $op == 3 && !length($data) && $p == length($job);
        fail('Invalid inter-page metadata') unless $op == 2 && length($data) <= 4092;
    }
}
# CUPS serializes boolean true as bare CNDuplex as well as CNDuplex=True.
sub canon_duplex { return $_[0] =~ /(?:^|\s)CNDuplex(?:=True)?(?:\s|$)/i; }
sub plan_pages {
    my ($pages, $copies, $duplex, $collate) = @_;
    my @plan;
    my $step = $duplex ? 2 : 1;
    for (1..($collate ? $copies : 1)) {
        for (my $i = 0; $i < @$pages; $i += $step) {
            for (1..($collate ? 1 : $copies)) {
                my $paired = $duplex && $i + 1 < @$pages;
                for my $side (0..($paired ? 1 : 0)) {
                    my ($parameters, $bands) = @{$pages->[$paired && !$side ? $i + 1 : $i]};
                    substr($parameters, 9, 1, chr((ord(substr($parameters, 9, 1)) & ~6) | ($paired ? ($side ? 2 : 4) : 0)));
                    push @plan, [$parameters, $bands];
                }
            }
        }
    }
    return @plan;
}
sub printer_snapshot {
    require JSON::PP;
    open(my $curl,'-|','/usr/bin/curl','--fail','--silent','--noproxy','*','--connect-timeout','1','--max-time','2','--max-filesize','16384',"http://$stationHost/printer/status") or return;
    local $/;my $body=<$curl>;my $ok=close($curl);
    my $s=$ok?eval{JSON::PP->new->max_size(16384)->max_depth(16)->decode($body)}:undef;
    return ref($s) eq 'HASH' && ($s->{schema}//0)==1 ? $s : undef;
}
sub control_snapshot {
    my ($job)=@_;
    for my $attempt(1..3){
        {my $s=printer_snapshot();
            if($s){fail('ESP job changed; retained checkpoint, no blind replay') unless ($s->{job_control}{id}//'') eq $job;return $s;}
        }
        select(undef,undef,undef,0.2) if $attempt<3;
    }
    fail('ESP job control unavailable after 3 attempts; retained checkpoint');
}
sub check_control {
    my ($job) = @_; my $paused=0;
    require JSON::PP;
    while (1) {
        my $s=control_snapshot($job);
        my $request=$s->{job_control}{request}//'';
        fail('Operator cancelled submission; buffered pages may still print. Inspect before retry.') if $request eq 'cancel_requested';
        if ($request eq 'resume_requested') {ack(0xF003,pack('C',2));return;}
        return unless $request eq 'pause_requested';
        if (!$paused) {ack(0xF003,pack('C',1));$paused=1;}
        status();select(undef,undef,undef,0.25);
    }
}
sub job_identity {
    my (@pages)=@_;require Digest::SHA;
    my $digest=Digest::SHA->new(256);$digest->add(($stationId//'')."\0");
    if(($ARGV[4]//'') =~ /(?:^|\s)job-uuid=(urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:\s|$)/i){$digest->add(lc($1));}
    else{$digest->add(($ARGV[0]//'')."\0");for my $p(@pages){for my $part($p->[0],@{$p->[1]}){$digest->add(pack('V',length($part)),$part);}}}
    return 'mac-'.substr($digest->hexdigest,0,56);
}
sub pending_matches {
    my ($id)=@_;require JSON::PP;return 0 unless -f $pending && -s $pending<=1024;
    open(my $f,'<',$pending) or return 0;my $raw=do{local $/;<$f>};close($f);
    my $r=eval{JSON::PP::decode_json($raw)};return ref($r) eq 'HASH'&&($r->{id}//'') eq $id;
}
sub retire_pending {
    my ($s)=@_;require JSON::PP;
    return 0 unless -f $pending && -s $pending<=1024 && ref($s) eq 'HASH' && ($s->{schema}//0)==1;
    my $j=$s->{job_control};my $c=$s->{capt};
    return 0 unless ref($j) eq 'HASH' && ref($c) eq 'HASH' && $s->{connected} && $s->{responsive} && $c->{fresh} && !$j->{active};
    return 0 if grep {$c->{$_}} qw(service_error paper_jam cover_open paper_required);
    my @n=map {$c->{$_}} qw(decoded started exiting completed);
    return 0 if grep {!defined($_)||$_!~/\A[0-9]+\z/||$_!=$n[0]} @n;
    return 0 unless ($c->{frame_hex}//'')=~/\Aa8a03c00[0-9a-f]{112}\z/i;
    my $raw=pack('H*',$c->{frame_hex});return 0 if unpack('x12v',$raw)&0x84;
    open(my $f,'<',$pending) or return 0;my $r=eval{JSON::PP::decode_json(do{local $/;<$f>})};close($f);
    return 0 unless ref($r) eq 'HASH' && ($r->{id}//'')=~/\Amac-[0-9a-f]{56}\z/;
    my $same=($j->{id}//'') eq $r->{id};
    my $ended=$same && (($j->{state}//'') eq 'completed' || (($j->{state}//'') eq 'cancelled' && ($j->{printer_cancel}//'') eq 'cleared'));
    # ponytail: retire only a clean terminal/empty ESP snapshot; active, foreign
    # and unresolved jobs retain their receipt. Never replay the retired file.
    return 0 unless $ended || (!(length($j->{id}//'')) && !$n[0]);
    my $archive="$cache/pending-retired-".time."-$$.json";
    return 0 if -e $archive;
    rename($pending,$archive) or return 0;
    print STDERR "INFO: Archived previous LAN receipt after verified printer cleanup; no old pages resent.\n";
    return 1;
}
sub recover_stopped_queue {
    my ($s,$queue,$local)=@_;
    local $ENV{LC_ALL}='C';
    open(my $p,'-|','/usr/bin/lpstat','-p',$queue,'-l') or return;
    my $text=do{local $/;<$p>}//'';my $ok=close($p);
    return unless $ok && $text=~/\bdisabled\b/;
    # Cloud stops came from older backends; this one waits/archives and never
    # resends, so resuming is safe once the server has been asked.
    my $cloud=$text=~/Unresolved different cloud job|Cloud job stopped; inspect server job|Cloud request failed; retained receipt|Cloud receipt exists but cloud is not configured/;
    reconcile_cloud() if $cloud;
    my $cleaned=$text=~/Previous result uncertain; inspect pending\.txt/ ? ($local && retire_pending($s)) : $cloud;
    return unless $cleaned;
    # Resume only our uncertainty stop after cleanup, never an operator pause.
    system('/usr/sbin/cupsenable',$queue)==0 or warn "Cannot resume cleaned local queue\n";
}
sub print_pages_attempt {
    my ($job,@pages) = @_;$activeJob=$job;
    @completedSheets=(0);$lastCompleted=-1;
    for my $p (@pages){push @completedSheets,$completedSheets[-1]+((ord(substr($p->[0],9,1))&4)?0:1);}
    ack(0xF002,$job);
    require JSON::PP;
    my $text=sub {my ($value,$limit)=@_;my $s=eval {decode('UTF-8',$value,FB_CROAK)}; $s='' if $@;$s =~ s/[\x00-\x1f\x7f]/ /g;chop($s) while length(encode('UTF-8',$s))>$limit;return $s;};
    my $meta=JSON::PP->new->utf8->encode({title=>$text->($ARGV[2],128),client_name=>$text->((uname())[1],96),client_os=>'macos'});
    ack(0xF004,$meta) if $metadataSupported;
    $resumeBase=0;
    if($recoverySupported){
        my $r=ack(0xF005,join('',map {chr(ord(substr($_->[0],9,1))&6)} @pages));
        fail('Invalid recovery checkpoint') unless length($r)==6;
        $resumeBase=unpack('x2V',$r);
        if($resumeBase==0xFFFFFFFD){unlink($pending) if -e $pending;return;}
        fail('Operator cancelled submission; inspect buffered sheets.') if $resumeBase==0xFFFFFFFE;
        fail('RECOVERY_WAIT: ESP waiting for printer restart / ready') if $resumeBase==0xFFFFFFFF;
        fail('Invalid recovery offset') if $resumeBase>@pages;
    }
    ack(0xF001, pack('V', scalar(@pages)));
    splice(@pages,0,$resumeBase);
    my $model = command(0xA1A1);
    fail('Printer model mismatch') unless substr($model, 2, 2) eq "\x94\x2a";
    my @c = status();
    fail('Printer has an unresolved page') if grep { $_ != $c[0] } @c;
    unless($recoverySupported && -e $pending){
    sysopen(my $marker, $pending, O_WRONLY | O_CREAT | O_EXCL, 0600)
        or fail('Uncertain previous job; inspect pending.txt before resuming');
    print $marker JSON::PP::encode_json({schema=>1,id=>$job}) or fail('Cannot write pending marker');
    close($marker) or fail('Cannot save pending marker');
    }
    ack(0xA3A2);
    my $reserved = ack(0xA2A0, pack('vvV', 0, 30, 0));
    fail('Invalid reservation') unless length($reserved) == 4;
    my $id = unpack('x2v', $reserved);
    ack(0xE1A1, info($id, 1, 0));
    ack($_) for (0xE0A3, 0xE0A2, 0xE0A4);
    ack(0xE0A5, pack('VvCCx8', 0xADEADBEE, 0, 0, 0));
    my $page = 0;
    for my $entry (@pages) {
        check_control($job);
        my ($parameters, $bands) = @$entry;
        ++$page;
        my $deadline = active_time() + 60;
        while ($page > 2) { @c = status(); last if $c[1] >= $page - 2; fail('Engine start uncertain') if active_time() > $deadline; select(undef, undef, undef, 0.2); }
        check_control($job);
        my ($w, $h) = unpack('vv', substr($parameters, 0x22, 4));
        my $shift = ord(substr($parameters, 0x11, 1));
        my $source = ack(0xE1A9, pack('CCvvCC', ord(substr($parameters, 8, 1)),
            ord(substr($parameters, 0x28, 1)), $w >> ($shift & 15), $h >> ($shift >> 4),
            1, ord(substr($parameters, 9, 1)) & 8));
        fail('A4 cassette 1 unavailable') unless $source eq "\0\1";
        substr($parameters, 0x0A, 1, "\1");
        command(0xD0A9, $parameters, 0);
        for my $band (@$bands) {
            for (my $i = 0; $i < length($band); $i += 4092) {
                command(0xC0A0, substr($band, $i, 4092), 0);
            }
        }
        command(0xC0A4, '', 0);
        $deadline = active_time() + 20;
        while (1) { @c = status(); last if $c[0] >= $page; fail('Decode timeout') if active_time() > $deadline; select(undef, undef, undef, 0.5); }
        fail('Unexpected decoded page count') unless $c[0] == $page;
        check_control($job);
        ack(0xE1A1, info($id, 2, $page));
        ack(0xE0A7, pack('v', $page));
        ack(0xE1A1, info($id, 6, $page));
        print STDERR "INFO: Submitted image $page/", scalar(@pages), "\n";
    }
    my $deadline = active_time() + 60;
    while (1) { @c = status(); last if $c[3] >= $page; fail('Completion uncertain') if active_time() > $deadline; sleep 1; }
    ack(0xE1A1, info($id, 4, $page));
    ack(0xE0A9, pack('v', $id));
    unlink($pending) or fail('Cannot clear pending marker');
}
sub print_pages {
    my (@pages)=@_;my $job=job_identity(@pages);
    while(1){
        my $ok=eval {print_pages_attempt($job,@pages);1};return if $ok;
        my $error=$@;
        die $error unless $recoverySupported && ($error =~ /^RECOVERY_WAIT:/ || -e $pending) && $error !~ /Operator cancelled/;
        $error =~ s/[\r\n]+/ /g;print STDERR "INFO: Đang nối lại đúng lệnh LAN: $error\n";
        close($socket) if $socket;sleep 1;
        while(1){
            # A reboot loses ESP RAM checkpoints; never seed a replacement job and replay blindly.
            control_snapshot($job);
            $socket=IO::Socket::INET->new(PeerAddr=>$stationHost,PeerPort=>$stationPort,Proto=>'tcp',Timeout=>5);
            last if $socket;sleep 1;
        }
        $socket->autoflush(1);
    }
}
sub lan_profile {
    my ($host)=@_;
        require JSON::PP;
        open(my $info,'-|','/usr/bin/curl','--fail','--silent','--noproxy','*','--connect-timeout','1','--max-time','2','--max-filesize','4096',"http://$host/setup/profile.json") or die 'profile';
        my $body='';while(length($body)<=4096){my $n=read($info,my $part,1024);last unless $n;$body.=$part;}close($info) or die 'profile';
        my $profile=JSON::PP->new->max_size(4096)->decode($body);
        die 'Wrong LAN station' unless ($profile->{schema}//0)==1 && ($profile->{model}//'') eq 'LBP3300' && (!$stationId || ($profile->{id}//'') eq $stationId);
        return $profile;
}
# Native CUPS monitor: no USB ownership, no print submission, no queue resume.
sub monitor {
    my ($host,$queue,$once)=@_;
    if($queue =~ /\AESP32_esp32([0-9a-f]{12})\z/){$stationId="esp32-$1";$cache.="/$stationId";$pending="$cache/pending.txt";}

    fail('Invalid monitor address/queue') unless $host =~ /\A(?:[0-9]{1,3}\.){3}[0-9]{1,3}\z/ &&
      !grep({$_>255} split /\./,$host) && $queue =~ /\A(?:ESP32_esp32[0-9a-f]{12}|Canon_LBP3300_ESP32)\z/;
    require JSON::PP;require File::Temp;
    my ($file,$path)=File::Temp::tempfile('esp-status-XXXX',TMPDIR=>1,UNLINK=>1);close($file);
    my $nextRecover=0;
    while(1){
      my ($state,$local);
      eval {
        lan_profile($host);
        open(my $curl,'-|','/usr/bin/curl','--fail','--silent','--noproxy','*','--connect-timeout','2','--max-time','3',"http://$host/printer/status") or die 'curl';
        my $json='';while(length($json)<=65536){my $n=read($curl,my $part,4096);last unless $n;$json.=$part;}close($curl);
        $state=JSON::PP->new->max_size(65536)->max_depth(16)->decode($json);
        die 'schema' unless ref($state) eq 'HASH' && ($state->{schema}//0)==1;
        $local=1;
      };
      if($@ && $stationId){
        eval {my $c=cloud_config();$state=cloud_request($c,'GET','status') if $c;
          die 'schema' unless $state&&($state->{schema}//0)==1&&($state->{station_id}//'') eq $stationId;};
        $state=undef if $@;
      }
      if($stationId){
        eval {my $dest="/Library/Printers/ESP32Printer/cloud-status-$stationId.json";
          open(my $f,'>',$dest.'.tmp') or die 'cache';chmod(0644,$dest.'.tmp');
          my %view;for my $k(qw(schema connected responsive capt job_control active total completed)){ $view{$k}=$state->{$k} if $state && exists $state->{$k}; }
          print $f JSON::PP::encode_json({received_at=>time,status=>\%view});close($f) or die 'cache';rename($dest.'.tmp',$dest) or die 'cache';};
      }
      # Read-only monitor: CUPS-Add-Modify-Printer can stop/restart active backends.
      # The submitting backend owns CUPS STATE/ATTR updates; the status app reads this cache.
      # LAN receipts recover every loop; a stuck cloud receipt GETs at most every 30 s.
      if(-e $pending || time>=$nextRecover){recover_stopped_queue($state,$queue,$local?1:0);$nextRecover=time+30;}
      last if $once;
      # The status app reads LAN itself; the cache matters only for pending work or cloud fallback.
      sleep(($local && !-e $pending && !-e "$cache/cloud-job.json") ? 15 : 3);
    }
}
sub main {
    if(@ARGV==3 && ($ARGV[0] eq '--enroll'||$ARGV[0] eq '--enroll-cloud')){enroll($ARGV[1],$ARGV[2],$ARGV[0] eq '--enroll-cloud');return 0;}
    # Installer: ask the server about an old receipt with the current credential.
    if(@ARGV>=2 && $ARGV[0] eq '--resolve-cloud'){
      fail('Invalid station') unless $ARGV[1]=~/\Aesp32-[0-9a-f]{12}\z/;$stationId=$ARGV[1];$cache.="/$stationId";
      my $until=time+(($ARGV[2]//0)=~/\A([0-9]{1,5})\z/?$1:0);
      while(-e "$cache/cloud-job.json"){
        my $state=reconcile_cloud();last unless -e "$cache/cloud-job.json";
        if(time>=$until){print "Previous cloud job still ".($state||'unknown')." on server; receipt kept, the next print resolves it.\n";exit 3;}
        print "Waiting for previous cloud job (server: ".($state||'unknown').")...\n";sleep 10;
      }
      return 0;
    }
    if(@ARGV>=3 && ($ARGV[0] eq '--monitor' || $ARGV[0] eq '--monitor-once')){
      monitor($ARGV[1],$ARGV[2],$ARGV[0] eq '--monitor-once');return 0;
    }
    if (@ARGV == 1 && $ARGV[0] eq '--self-test') {
        my $page = "\0" x 40; substr($page, 2, 3, "\x94\x2a\x02");
        my $body = packet(0xD0A0, $page) . packet(0xD0A4, "\0" x 8) . packet(0xD0A1) .
            pack('vvV', 0x8200, 256, 11) . 'abc' . packet(0xC0A4) . packet(0xD0A2) . packet(4, "\0" x 4);
        my $job = 'dBMpM`obED|~|000ccp0' . $body . packet(2, "\0" x 108) . $body . packet(3);
        my @p = pages($job); fail('Parser self-test') unless @p == 2 && $p[1][1][0] eq 'abc';
        for my $bad (substr($job, 0, -1), $job . 'x') { eval { pages($bad) }; fail('Bad input accepted') unless $@; }
        fail('Job info layout') unless length(info(1, 2, 3)) == 72 && unpack('x4V', info(1, 2, 3)) == 3;
        for my $options ('CNDuplex', 'CNDuplex=True', 'sides=one-sided CNDuplex BindEdge=Top') {
            fail('CUPS boolean duplex') unless canon_duplex($options);
        }
        for my $options ('', 'CNDuplex=False', 'noCNDuplex', 'OtherCNDuplex=True') {
            fail('CUPS simplex') if canon_duplex($options);
        }
        my @pair = ([packet(0xD0A0, $page), ['front']], [packet(0xD0A0, $page), ['back']]);
        my @plan = plan_pages(\@pair, 2, 1, 1);
        fail('Duplex planner') unless @plan == 4 && $plan[0][1][0] eq 'back' && $plan[1][1][0] eq 'front' &&
            (ord(substr($plan[0][0], 9, 1)) & 6) == 4 && (ord(substr($plan[1][0], 9, 1)) & 6) == 2;
        push @pair, $pair[0]; @plan = plan_pages(\@pair, 1, 1, 1);
        fail('Odd duplex page') unless @plan == 3 && !(ord(substr($plan[2][0], 9, 1)) & 6);
        print "PASS: system Perl backend parser, malformed jobs, CAPT job-info layout\n";
        return;
    }
    if (!@ARGV) { print "network esp32capt \"Canon LBP3300\" \"ESP32-S3 CAPT LAN\"\n"; return; }
    fail('Invalid CUPS arguments') unless @ARGV == 5 || @ARGV == 6;
    # No proprietary Canon backchannel server: let filter use its PPD defaults.
    POSIX::close(3); POSIX::close(4);
    my ($host, $port, $id) = ($ENV{DEVICE_URI} // '') =~ m{\Aesp32capt://([a-zA-Z0-9.-]+)(?::([0-9]+))?(?:/(esp32-[0-9a-f]{12}))?/?\z};
    if ($id) { $stationId=$id; $cache .= "/$id"; $pending = "$cache/pending.txt"; }
    fail('Invalid device URI') unless $host;
    $stationHost=$host;$stationPort=$port||9100;
    my $lanIdentity=0;
    eval {my $profile=lan_profile($host);$lanIdentity=1;
      $metadataSupported=($profile->{lan_metadata_version}//0)>=1;$recoverySupported=($profile->{lan_recovery_version}//0)>=1;};
    my $duplex = canon_duplex($ARGV[4]);
    fail('Select Canon Print Style / Binding Location for duplex') if !$duplex && $ARGV[4] =~ /two-sided|duplex=(?:duplex|tumble)/i;
    my $collate = $ARGV[4] !~ /(?:^|\s)Collate=False(?:\s|$)/i;
    fail('Copies must be 1..99') unless $ARGV[3] =~ /\A[0-9]+\z/ && $ARGV[3] >= 1 && $ARGV[3] <= 99;
    my $input = \*STDIN;
    if (@ARGV == 6) { open($input, '<', $ARGV[5]) or fail('Cannot open spool file'); }
    binmode($input);
    my $job = '';
    while (1) {
        my $n = read($input, my $part, 65536); fail('Cannot read spool file') unless defined $n;
        last unless $n; $job .= $part; fail('Job exceeds 20 MiB') if length($job) > 20 * 1024 * 1024;
    }
    my @pages = pages($job); # Validate the entire job before touching USB.
    sysopen(my $lock, "$cache/lock", O_WRONLY | O_CREAT, 0600) or fail('Cannot open local lock');
    flock($lock, LOCK_EX) or fail('Cannot lock local printer');
    my @plan = plan_pages(\@pages, $ARGV[3], $duplex, $collate);
    if(-e $pending && (!$recoverySupported || !pending_matches(job_identity(@plan)))){
        retire_pending(printer_snapshot()) if $lanIdentity;
        fail('Previous result uncertain; inspect pending.txt') if -e $pending;
    }
    my $cloud;
    my $cloudDuplex=$duplex?($ARGV[4]=~/(?:BindEdge=Top|Duplex=DuplexTumble|sides=two-sided-short-edge)/i?3:2):1;
    if(cloud_was_selected(\@pages,$ARGV[3],$cloudDuplex,$collate)){
        $cloud=cloud_config();fail('Not resent: cloud receipt exists but cloud is not configured') unless $cloud;
        cloud_print($cloud,\@pages,$ARGV[3],$cloudDuplex,$collate,$job);return;
    }
    $socket = IO::Socket::INET->new(PeerAddr => $host, PeerPort => ($port || 9100), Proto => 'tcp', Timeout => 5) if !$stationId||$lanIdentity;
    if(!$socket){
        $cloud=cloud_config();fail('Cannot connect to ESP; cloud fallback not configured') unless $cloud;
        cloud_print($cloud,\@pages,$ARGV[3],$cloudDuplex,$collate,$job);return;
    }
    $socket->autoflush(1);
    print_pages(@plan);
    close($socket);
}
eval { main(); 1 } or do { my $error=$@||'Unknown print failure'; print STDERR 'ERROR: ', $error; exit 5 if $error =~ /^Not resent:/; if($error =~ /^Operator cancelled/){unlink($pending) if -e $pending;exit 5;}exit 4; };
