"""Production cloud receipt reconciliation (Mac/Ubuntu backend) against fake server GETs."""
from pathlib import Path
import subprocess,tempfile

source=Path('mac_backend.pl').read_text().split('sub main {',1)[0]
test=r'''
require JSON::PP;
$cache=$ARGV[0];$pending="$cache/pending.txt";$stationId='esp32-98c377a136b0';@ARGV=(421,'user','Title',1,'');
my $p="\0" x 64;substr($p,0,4,pack('vv',0xD0A0,44));substr($p,6,3,"\x94\x2a\x02");substr($p,34,4,pack('vv',2480,3507));
my @pages=([$p,['abc']]);
my $id='client-'.('a'x48);my $hash='b'x64;my $response;my $fail='';my @calls;my $config=1;
{no warnings 'redefine';
 *cloud_config=sub{return $config?{schema=>1,station_id=>$stationId,token=>'test-only'}:undef;};
 *cloud_request=sub{my($c,$method,$path,$body,$sha,$title,$quick)=@_;
  die 'Unexpected upload or retry' unless $method eq 'GET' && $path eq "jobs/$id" && !defined($body) && $quick;
  push @calls,$path;die "$fail\n" if $fail;return ref($response) eq 'CODE'?$response->():$response;
 };
}
sub receipt {my ($spool)=@_;open(my $f,'>',"$cache/cloud-job.json") or die $!;print $f JSON::PP::encode_json({id=>$id,sha256=>$hash,spool_id=>$spool//400});close($f);}
sub archived {opendir(my $d,$cache);my @n=grep{/\Acloud-$_[0]-/}readdir($d);closedir($d);unlink map{"$cache/$_"}@n;return scalar @n;}
$response={schema=>1,station_id=>$stationId,client_job_id=>$id,sha256=>$hash,state=>'completed'};
receipt();
for my $error('Cloud request failed; retained receipt, retry same job only','Cloud HTTP 401','Cloud HTTP 403','Cloud HTTP 500'){
 $fail=$error;die "Lost receipt on $error" if reconcile_cloud() || !-e "$cache/cloud-job.json";
}
$fail='';
for my $state(qw(queued claimed downloading printing waiting_printer paused)){
 $response->{state}=$state;die "Archived running job ($state)" unless reconcile_cloud() eq $state && -e "$cache/cloud-job.json";
}
$response->{state}='completed';
for my $key(qw(schema station_id client_job_id sha256)){
 my $saved=$response->{$key};$response->{$key}=$key eq 'schema'?2:'wrong';die 'Ignored identity/hash mismatch' if reconcile_cloud() || !-e "$cache/cloud-job.json";$response->{$key}=$saved;
}
die 'Completed receipt not finalized' unless reconcile_cloud() eq 'completed' && !-e "$cache/cloud-job.json";
open(my $f,'<',"$cache/cloud-completed.json");my $r=JSON::PP::decode_json(do{local $/;<$f>});close($f);
die 'Receipt changed' unless $r->{id} eq $id && $r->{sha256} eq $hash && $r->{spool_id}==400;unlink("$cache/cloud-completed.json");
for my $state(qw(failed cancelled uncertain)){$response->{state}=$state;receipt();die "Ended $state kept" unless reconcile_cloud() eq $state && archived($state)==1 && !-e "$cache/cloud-job.json";}
for my $gone('Cloud HTTP 404','Cloud HTTP 410'){$fail=$gone;receipt();die "$gone kept" unless reconcile_cloud() eq 'missing' && archived('missing')==1;}
$fail='';
$config=0;receipt();die 'Uncheckable receipt kept' unless reconcile_cloud() eq 'unverifiable' && archived('unverifiable')==1;$config=1;
open($f,'>',"$cache/cloud-job.json");close($f);die 'Empty receipt kept' unless reconcile_cloud() eq 'invalid' && archived('invalid')==1;
die 'No GET validation' unless @calls;
print "PASS: old receipt GET-validated; completed/failed/cancelled/uncertain/404/410/no credential archived; running, auth/network errors and mismatches kept; no PUT/replay\n";

# New CUPS job behind a receipt still printing: wait, never stop the queue.
my @sleeps;my $polls=0;{no warnings 'redefine';*main::fake_sleep=sub{push @sleeps,$_[0];};}
$response=sub{return {schema=>1,station_id=>$stationId,client_job_id=>$id,sha256=>$hash,state=>++$polls<3?'printing':'completed'};};
receipt(399);die 'New job forced to cloud' if cloud_was_selected(\@pages,1,1,1);
die 'Did not wait for running job' unless $polls==3 && "@sleeps" eq '10 10' && !-e "$cache/cloud-job.json";
# Its own retry resumes the same idempotent upload; no GET is needed.
my ($own)=map{$_->[0]}cloud_parts(\@pages,1,1,1);my $saved=$id;$id=$own;receipt(421);@calls=();
die 'Own receipt not resumed' unless cloud_was_selected(\@pages,1,1,1) && !@calls;
# After its receipt was archived as cancelled, the same CUPS job is never resent.
$response={schema=>1,station_id=>$stationId,client_job_id=>$id,sha256=>$hash,state=>'cancelled'};$hash=$response->{sha256};
reconcile_cloud();eval{cloud_was_selected(\@pages,1,1,1)};die 'Cancelled job resent' unless $@=~/^Not resent:/;
$ARGV[0]=422;die 'Other job blocked' if cloud_was_selected(\@pages,1,1,1);$ARGV[0]=421;$id=$saved;
print "PASS: new job waits for running receipt then prints; own retry resumes; archived job never resent\n";

$response={schema=>1,station_id=>$stationId,client_job_id=>$id,sha256=>$hash,state=>'completed'};
receipt();recover_stopped_queue(undef,'ESP32_esp3298c377a136b0',0);
die 'Cloud cleanup required LAN' if -e "$cache/cloud-job.json";
'''
with tempfile.TemporaryDirectory() as folder:
    root=Path(folder);calls=root/'resumed';lpstat=root/'lpstat';enable=root/'cupsenable'
    lpstat.write_text('#!/bin/sh\necho "printer Q disabled since now - Unresolved different cloud job; inspect cloud-job.json"\n');lpstat.chmod(0o700)
    enable.write_text('#!/bin/sh\nprintf "%s\\n" "$1" > "'+str(calls)+'"\n');enable.chmod(0o700)
    program='BEGIN{*CORE::GLOBAL::sleep=sub{main::fake_sleep(@_)}}\nsub fake_sleep{}\n'+source.replace('/usr/bin/lpstat',str(lpstat)).replace('/usr/sbin/cupsenable',str(enable))
    script=Path(folder,'check.pl');script.write_text(program+test)
    subprocess.run(['/usr/bin/perl',str(script),folder],check=True)
    assert calls.read_text().strip()=='ESP32_esp3298c377a136b0'
    print('PASS: monitor resumes a queue stopped by an older cloud receipt error after asking the server')
