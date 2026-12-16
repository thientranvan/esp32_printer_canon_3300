"""Exercise receipt retirement and queue recovery; files and fake CUPS commands only."""
from pathlib import Path
import subprocess, tempfile, json, sys

source = Path('mac_backend.pl').read_text().split('sub main {', 1)[0]
test = r'''
require JSON::PP;
$cache=$ARGV[0];$pending="$cache/pending.txt";
my $id='mac-'.('a'x56);
sub reset_marker {open(my $f,'>',$pending) or die $!;print $f JSON::PP::encode_json({schema=>1,id=>$id});close($f);}
my $s={schema=>1,connected=>1,responsive=>1,job_control=>{id=>'',active=>0},capt=>{
 fresh=>1,decoded=>0,started=>0,exiting=>0,completed=>0,frame_hex=>'a8a03c00'.('00'x56)}};
reset_marker();my $before=do{open(my $f,'<',$pending);local $/;<$f>};
for my $fault(qw(service_error paper_jam cover_open paper_required)){
 $s->{capt}{$fault}=1;die 'Retired physical fault' if retire_pending($s);delete $s->{capt}{$fault};
}
$s->{capt}{fresh}=0;die 'Retired stale status' if retire_pending($s);$s->{capt}{fresh}=1;
$s->{job_control}{active}=1;die 'Retired active job' if retire_pending($s);$s->{job_control}{active}=0;
$s->{capt}{decoded}=1;die 'Retired unequal counters' if retire_pending($s);$s->{capt}{decoded}=0;
$s->{capt}{frame_hex}='a8a03c00'.('00'x8).'8400'.('00'x46);
die 'Retired busy engine' if retire_pending($s);$s->{capt}{frame_hex}='a8a03c00'.('00'x56);
for my $state(qw(uncertain waiting_printer paused printing failed)){
 $s->{job_control}={id=>$id,active=>0,state=>$state};die 'Retired unresolved own job' if retire_pending($s);
}
$s->{job_control}={id=>'mac-'.('b'x56),state=>'completed',active=>0};die 'Retired foreign job' if retire_pending($s);
$s->{job_control}={id=>$id,state=>'cancelled',printer_cancel=>'unverified',active=>0};
die 'Retired unverified cancel' if retire_pending($s);
$s->{job_control}{printer_cancel}='cleared';die 'Clean cancel blocked' unless retire_pending($s);
die 'Marker remains' if -e $pending;
my @archive=glob("$cache/pending-retired-*.json");die 'No audit archive' unless @archive==1;
open(my $f,'<',$archive[0]);my $after=do{local $/;<$f>};die 'Receipt changed' unless $before eq $after;close($f);
unlink($archive[0]);reset_marker();$s->{job_control}={id=>'',active=>0};die 'Empty cleaned ESP blocked' unless retire_pending($s);
@archive=glob("$cache/pending-retired-*.json");unlink($archive[0]);reset_marker();
$s->{job_control}={id=>$id,state=>'completed',active=>0};die 'Completed receipt blocked' unless retire_pending($s);
print "PASS: clean cancelled/completed/empty ESP retires receipt without replay; faults, foreign/active/uncertain jobs and stale/busy status retain it\n";
'''
with tempfile.TemporaryDirectory() as folder:
    script = Path(folder, 'check.pl')
    script.write_text(source + test)
    subprocess.run(['/usr/bin/perl', str(script), folder], check=True)
    root=Path(folder)
    state=root/'queue-state';calls=root/'resume-calls'
    lpstat=root/'lpstat';enable=root/'cupsenable'
    lpstat.write_text('#!/bin/sh\ncat "'+str(state)+'"\n');lpstat.chmod(0o700)
    enable.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "'+str(calls)+'"\n');enable.chmod(0o700)
    fake=source.replace('/usr/bin/lpstat',str(lpstat)).replace('/usr/sbin/cupsenable',str(enable))
    setup=test[:test.index('reset_marker();my $before=')]
    queue='ESP32_esp321051db78a8fc'
    for reason,expected in [('idle',False),('disabled - Paused by operator',False),
                            ('disabled - Previous result uncertain; inspect pending.txt',True)]:
        for p in root.glob('pending-retired-*.json'):p.unlink()
        calls.unlink(missing_ok=True);state.write_text(reason)
        script.write_text(fake+setup+f"\nreset_marker();recover_stopped_queue($s,'{queue}',1);\n")
        subprocess.run(['/usr/bin/perl',str(script),folder],check=True)
        assert calls.exists()==expected
        assert (root/'pending.txt').exists()!=expected
        if expected:assert calls.read_text().strip()==queue
    print('PASS: resumes only backend uncertainty stop after verified cleanup; preserves idle/operator-paused queues')
    # Exercise the actual monitor entry point, not a manually assigned $pending.
    cache=root/'cache';own=cache/'esp32-1051db78a8fc';other=cache/'esp32-98c377a136b0'
    own.mkdir(parents=True);other.mkdir()
    marker=json.dumps({'schema':1,'id':'mac-'+'a'*56})
    (own/'pending.txt').write_text(marker);(other/'pending.txt').write_text(marker)
    fixture=root/'status.json';fixture.write_text(json.dumps({'schema':1,'connected':True,'responsive':True,
        'job_control':{'id':'','active':False},'capt':{'fresh':True,'decoded':0,'started':0,'exiting':0,'completed':0,'frame_hex':'a8a03c00'+'00'*56}}))
    curl=root/'curl'
    curl.write_text('#!'+sys.executable+'\nimport sys,json\nfrom pathlib import Path\n'+
        'print(json.dumps({"schema":1,"model":"LBP3300","id":"esp32-1051db78a8fc"}) if sys.argv[-1].endswith("/setup/profile.json") else Path('+repr(str(fixture))+').read_text())\n')
    curl.chmod(0o700);calls.unlink(missing_ok=True)
    program=fake.replace('/usr/bin/curl',str(curl)).replace("'/Library/Application Support/ESP32Printer'",repr(str(cache))).replace('/Library/Printers/ESP32Printer',str(root))
    script.write_text(program+f"\nmonitor('127.0.0.1','{queue}',1);\n")
    subprocess.run(['/usr/bin/perl',str(script)],check=True)
    assert not (own/'pending.txt').exists() and list(own.glob('pending-retired-*.json'))
    assert (other/'pending.txt').read_text()==marker
    assert calls.read_text().strip()==queue
    print('PASS: actual monitor retires station-specific receipt, resumes its queue, preserves other stations')
