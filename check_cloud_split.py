"""Oversized cloud jobs split into whole-sheet parts; station plans concatenate to the unsplit plan."""
from pathlib import Path
import shutil,subprocess,tempfile

source=Path('mac_backend.pl').read_text().split('sub main {',1)[0]
test=r'''
require JSON::PP;
$cache=$ARGV[0];$stationId='esp32-1051db78a8fc';@ARGV=('35','user','Bai 6',1,'');
my $p="\0" x 64;substr($p,0,4,pack('vv',0xD0A0,44));substr($p,6,3,"\x94\x2a\x02");substr($p,34,4,pack('vv',2480,3507));substr($p,44,4,pack('vv',0xD0A4,12));substr($p,56,8,pack('vvvv',0xD0A1,4,0xD0A2,4));
# Page i: first band tags it; filler bands/bytes push the job past 4096 bands or 4 MiB.
sub job {my ($count,$bands,$bytes)=@_;return [map{[$p,[sprintf('P%02d',$_).('x' x $bytes),('y') x ($bands-1)]]}1..$count];}
my $n=0;sub dump_parts {my $dir="$cache/".$n++;mkdir $dir;my $k=0;for(@_){open(my $f,'>',sprintf('%s/%02d',$dir,$k++)) or die;binmode($f);print $f ${$_->[2]};close($f);}print "$dir ".scalar(@_)."\n";}
for my $count(5,6){for my $duplex(1,2,3){for my $copies(1,3){for my $collate(0,1){
  print "CASE $count $duplex $copies $collate\n";
  dump_parts(cloud_parts(job($count,1,0),$copies,$duplex,$collate));
  my @split=cloud_parts(job($count,1500,0),$copies,$duplex,$collate);dump_parts(@split);
  my %seen;die 'duplicate part id' if grep{$seen{$_->[0]}++}@split;
}}}}
print "CASE 5 3 2 1\n";dump_parts(cloud_parts(job(5,1,0),2,3,1));dump_parts(cloud_parts(job(5,1,1536*1024),2,3,1));
# One part keeps the unsplit identity, so receipts from before the split still match.
require Digest::SHA;my ($one)=cloud_parts(job(2,1,0),2,3,1);
die 'single-part identity changed' unless $one->[0] eq 'client-'.substr(Digest::SHA::sha256_hex(join("\0",$stationId,$ARGV[0],$one->[1])),0,48);
eval{cloud_parts(job(2,2100,0),1,3,1)};die 'oversized sheet must end the job, not stop the queue' unless $@=~/^Not resent:/;

# Upload: parts in order, one receipt at a time; resume after a completed or an open part.
my @parts=cloud_parts(job(5,1500,0),1,3,1);die 'parts' unless @parts==3;
my (@puts,@titles,%state);
{no warnings 'redefine';*cloud_config=sub{return {schema=>1,station_id=>$stationId,token=>'test-only'};};
 *cloud_request=sub{my($c,$method,$path,$body,$sha,$title)=@_;my ($id)=$path=~m{jobs/(client-[0-9a-f]{48})} or die 'path';
  if($method eq 'PUT'){die 'receipt must precede upload' unless -e "$cache/cloud-job.json";push @puts,$id;push @titles,$title;}
  my ($part)=grep{$_->[0] eq $id}@parts;return {schema=>1,station_id=>$stationId,client_job_id=>$id,sha256=>$part->[1],state=>$state{$id}//'completed'};};}
my $c=cloud_config();my $ids=sub{join ',',map{$_->[0]}@parts[@_]};
cloud_print($c,job(5,1500,0),1,3,1,'');
die 'parts out of order' unless "@puts" eq join(' ',map{$_->[0]}@parts) && -e "$cache/cloud-completed.json" && !-e "$cache/cloud-job.json";
die 'part titles' unless "@titles" eq 'Bai 6 (1/3) Bai 6 (2/3) Bai 6 (3/3)';
die 'finished job must not route to LAN' unless cloud_was_selected(job(5,1500,0),1,3,1);
sub receipt {my ($path,$part)=@_;open(my $f,'>',$path) or die;print $f JSON::PP::encode_json({id=>$part->[0],sha256=>$part->[1],spool_id=>35});close($f);}
unlink "$cache/cloud-completed.json";receipt("$cache/cloud-completed.json",$parts[0]);@puts=();
die 'completed part must route to cloud' unless cloud_was_selected(job(5,1500,0),1,3,1);
cloud_print($c,job(5,1500,0),1,3,1,'');die 'resend after completed part' unless join(',',@puts) eq $ids->(1,2);
receipt("$cache/cloud-job.json",$parts[1]);@puts=();
die 'open part must route to cloud' unless cloud_was_selected(job(5,1500,0),1,3,1);
cloud_print($c,job(5,1500,0),1,3,1,'');die 'resume open part' unless join(',',@puts) eq $ids->(1,2);
# A part ended on server ends the CUPS job (exit 5); later parts never go, a retry resends nothing.
unlink "$cache/cloud-completed.json";$state{$parts[1][0]}='cancelled';@puts=();
eval{cloud_print($c,job(5,1500,0),1,3,1,'')};
die 'cancelled part' unless $@=~/^Not resent: cloud job part 2\/3 cancelled/ && join(',',@puts) eq $ids->(0,1) && !-e "$cache/cloud-job.json";
eval{cloud_was_selected(job(5,1500,0),1,3,1)};die 'cancelled job resent on retry' unless $@=~/^Not resent:/;
print "PASS: parts upload in order with one receipt; resume after completed/open part; ended part stops the rest, never resent\n";
'''
cxx=shutil.which('clang++') or shutil.which('c++')
with tempfile.TemporaryDirectory() as tmp:
 folder=Path(tmp);script=folder/'split.pl'
 script.write_text('BEGIN{*CORE::GLOBAL::sleep=sub{}}\n'+source+test)
 out=subprocess.run(['perl',str(script),tmp],check=True,capture_output=True,text=True,timeout=120).stdout.splitlines()
 # Real station parser and planner: each part must parse (fits limits); print its plan.
 (folder/'plan.cpp').write_text('''#include "station/prepared_job.h"
#include <cstdio>
#include <fstream>
#include <iterator>
int main(int n,char**v){for(int a=1;a<n;++a){std::ifstream f(v[a],std::ios::binary);std::vector<uint8_t>b((std::istreambuf_iterator<char>(f)),{});
 Prepared::Job j;if(!Prepared::parse(b.data(),b.size(),j))return 1;for(auto s:j.plan)printf("%.3s/%u ",(const char*)j.pages[s.page].bands[0].data,s.flag);}}
''')
 subprocess.run([cxx,'-std=c++11','-I',str(Path.cwd()),str(folder/'plan.cpp'),'-o',str(folder/'plan')],check=True)
 def plan(line):
  directory,count=line.split();files=sorted(Path(directory).iterdir())
  assert len(files)==int(count)
  return subprocess.run([str(folder/'plan'),*map(str,files)],check=True,capture_output=True,text=True).stdout,len(files)
 cases=0
 for i,line in enumerate(out):
  if not line.startswith('CASE '):continue
  (whole,one),(split,parts)=plan(out[i+1]),plan(out[i+2])
  assert one==1 and parts>1 and whole==split,(line,whole,split)
  cases+=1
 assert cases==25
 print(out[-1])
print('PASS: 5/6 pages, simplex/long/short, copies 1/3, collate on/off and a >4 MiB job split into ESP-valid parts; station plan order and duplex pairs equal the unsplit job')
