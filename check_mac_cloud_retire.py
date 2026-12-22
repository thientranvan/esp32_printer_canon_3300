"""Use production cloud receipt reconciliation with fake authenticated GET responses."""
from pathlib import Path
import subprocess,tempfile

source=Path('mac_backend.pl').read_text().split('sub main {',1)[0]
test=r'''
require JSON::PP;
$cache=$ARGV[0];$pending="$cache/pending.txt";$stationId='esp32-98c377a136b0';$ARGV[0]=421;
my $id='client-'.('a'x48);my $hash='b'x64;my $response;my $fail=0;my @calls;
{no warnings 'redefine';
 *cloud_config=sub{return {schema=>1,station_id=>$stationId,token=>'test-only'};};
 *cloud_request=sub{my($c,$method,$path,$body,$sha,$title,$quick)=@_;
  die 'Unexpected upload or retry' unless $method eq 'GET' && $path eq "jobs/$id" && !defined($body) && $quick;
  push @calls,$path;die 'HTTP404' if $fail;return $response;
 };
}
sub receipt {open(my $f,'>',"$cache/cloud-job.json") or die $!;print $f JSON::PP::encode_json({id=>$id,sha256=>$hash,spool_id=>400});close($f);}
$response={schema=>1,station_id=>$stationId,client_job_id=>$id,sha256=>$hash,state=>'completed'};
receipt();$fail=1;die 'Lost receipt on HTTP error' if finish_completed_cloud();$fail=0;
for my $state(qw(queued claimed printing waiting_printer paused uncertain failed cancelled)){
 $response->{state}=$state;die 'Retired unfinished job' if finish_completed_cloud();
}
$response->{state}='completed';
for my $key(qw(schema station_id client_job_id sha256)){
 my $saved=$response->{$key};$response->{$key}=$key eq 'schema'?2:'wrong';die 'Ignored identity/hash mismatch' if finish_completed_cloud();$response->{$key}=$saved;
}
die 'Completed receipt not finalized' unless finish_completed_cloud();
die 'Pending upload remains' if -e "$cache/cloud-job.json";
open(my $f,'<',"$cache/cloud-completed.json");my $r=JSON::PP::decode_json(do{local $/;<$f>});close($f);
die 'Receipt changed' unless $r->{id} eq $id && $r->{sha256} eq $hash && $r->{spool_id}==400;
die 'New job forced to cloud' if cloud_was_selected([],1,1,1);
die 'No GET validation' unless @calls;
receipt();recover_stopped_queue(undef,'ESP32_esp3298c377a136b0',0);
die 'Cloud cleanup required LAN' if -e "$cache/cloud-job.json";
print "PASS: completed cloud receipt validated by GET identity/hash, no PUT/replay; unfinished/404/mismatches retain receipt; new job prefers LAN\n";
my $q='ESP32_esp3298c377a136b0';sub jobs {open(my $f,'>',"$cache/jobs") or die $!;print $f $_[0];close($f);}
for my $state(qw(cancelled failed)){
 $response->{state}=$state;receipt();jobs("$q-400 tvt 1 Mon\n");
 die "Retired $state receipt while CUPS job active" if finish_completed_cloud($q);
 $fail=1;jobs('');die 'Retired on HTTP error' if finish_completed_cloud($q);$fail=0;
 die "Ended $state receipt kept" unless finish_completed_cloud($q) && -e "$cache/cloud-$state-400.json" && !-e "$cache/cloud-job.json";
}
$response->{state}='uncertain';receipt();die 'Retired uncertain receipt' if finish_completed_cloud($q);
print "PASS: server cancelled/failed receipt archived only after its CUPS job ended; uncertain/HTTP error retained\n";
'''
with tempfile.TemporaryDirectory() as folder:
    root=Path(folder);calls=root/'resumed';lpstat=root/'lpstat';enable=root/'cupsenable'
    lpstat.write_text('#!/bin/sh\ncase "$*" in *not-completed*) cat "'+str(root/'jobs')+'" ;; *) echo "disabled - Unresolved different cloud job; inspect cloud-job.json" ;; esac\n');lpstat.chmod(0o700)
    enable.write_text('#!/bin/sh\nprintf "%s\\n" "$1" > "'+str(calls)+'"\n');enable.chmod(0o700)
    program=source.replace('/usr/bin/lpstat',str(lpstat)).replace('/usr/sbin/cupsenable',str(enable))
    script=Path(folder,'check.pl');script.write_text(program+test)
    subprocess.run(['/usr/bin/perl',str(script),folder],check=True)
    assert calls.read_text().strip()=='ESP32_esp3298c377a136b0'
