"""Run actual Perl/C# cloud conversion and safe route recovery; no real print/upload."""
from pathlib import Path
import json,struct,subprocess,tempfile,hashlib,re
from configure_cloud import validate,save

station='esp32-1051db78a8fc'
with tempfile.TemporaryDirectory() as tmp:
 folder=Path(tmp);config=json.dumps(dict(schema=1,station_id=station,token='t'*48)).encode()
 save(config,folder,station);assert (folder/'cloud.json').stat().st_mode&0o777==0o600
 for bad in [b'{}',b'x'*4097,json.dumps(dict(schema=1,station_id=station,token='bad\nheader')).encode()]:
  try:validate(bad)
  except (ValueError,TypeError):pass
  else:raise AssertionError('Bad config accepted')
 (folder/'cloud-job.json').touch()
 try:save(config,folder,station)
 except ValueError:pass
 else:raise AssertionError('Credentials overwritten with unresolved receipt')
 (folder/'cloud-job.json').unlink()
 source=Path('mac_backend.pl').read_text().split('# Native CUPS monitor:',1)[0]
 test=r'''
$cache=$ARGV[0];$stationId='esp32-1051db78a8fc';@ARGV=('285','user','Test',2,'CNDuplex');
my $p="\0" x 64;substr($p,0,4,pack('vv',0xD0A0,44));substr($p,6,3,"\x94\x2a\x02");substr($p,34,4,pack('vv',2480,3507));substr($p,44,4,pack('vv',0xD0A4,12));substr($p,56,8,pack('vvvv',0xD0A1,4,0xD0A2,4));
my @pages=([$p,['abc']],[$p,['xyz']]);
my $bytes=cloud_prepare(\@pages,2,3,1);
die 'header' unless substr($bytes,0,16) eq pack('a8vvCCv',"ESPJOB1\n",2,2,3,1,0);
die 'band' unless substr($bytes,84,7) eq pack('V',3).'abc';
require Digest::SHA;open(my $artifact,'>',"$cache/test.espjob") or die;binmode($artifact);print $artifact $bytes;close($artifact);
my $hash=Digest::SHA::sha256_hex($bytes);my @ids;my $drop=1;
no warnings 'redefine';*cloud_request=sub {
 my($c,$method,$path,$file,$actual)=@_;my($id)=$path=~m{jobs/(client-[a-f0-9]{48})};die 'id' unless $id;push @ids,$id;
 if($method eq 'PUT'){
  die 'receipt not persisted' unless -e "$cache/cloud-job.json";
  open(my $f,'<',$file) or die;binmode($f);my $body=do{local $/;<$f>};close($f);die 'raster mutated' unless $body eq $bytes && $actual eq $hash;
  if($drop-- >0){die 'lost upload response';}
 }
 return {schema=>1,station_id=>$stationId,client_job_id=>$id,sha256=>$hash,state=>$main::mockState//'completed'};
};
# A lost upload response retries in-process with the same ID; the queue never stops.
my $c=cloud_config();cloud_print($c,\@pages,2,3,1,'');die 'ID changed' unless @ids==2 && $ids[0] eq $ids[1] && "@slept" eq '15';die 'receipt retained after success' if -e "$cache/cloud-job.json";die 'completed retry route' unless cloud_was_selected(\@pages,2,3,1);
$ARGV[0]='286';die 'new job forced to cloud' if cloud_was_selected(\@pages,2,3,1);$ARGV[0]='285';
# Server ends the job: archive receipt, end CUPS job (exit 5), queue stays enabled; a CUPS retry is never resent.
$main::mockState='cancelled';$ARGV[0]='287';eval{cloud_print($c,\@pages,2,3,1,'')};
opendir(my $d,$cache);my @gone=grep{/\Acloud-cancelled-287-/}readdir($d);closedir($d);
die 'cancelled job not archived' unless $@=~/^Not resent:/ && @gone==1 && !-e "$cache/cloud-job.json";
eval{cloud_was_selected(\@pages,2,3,1)};die 'cancelled job resent on retry' unless $@=~/^Not resent:/;$main::mockState=undef;$ARGV[0]='285';
my @big=([$p,['x' x (4*1024*1024)]]);eval{cloud_prepare(\@big,1,1,1)};die 'limit' unless $@;
print "PASS: Perl CAPT conversion, options, lost response retried in-process with same ID, cleanup, limits\n";
'''
 f=folder/'test.pl';f.write_text('BEGIN{*CORE::GLOBAL::sleep=sub{push @main::slept,@_}}\nour @slept;\n'+source+test)
 subprocess.run(['perl',str(f),tmp],check=True,timeout=15)
 data=(folder/'test.espjob').read_bytes()
 validator=folder/'validate.cpp';validator.write_text('''#include "station/prepared_job.h"
#include <fstream>
#include <iterator>
int main(int n,char**v){std::ifstream f(v[1],std::ios::binary);std::vector<uint8_t>b((std::istreambuf_iterator<char>(f)),{});Prepared::Job j;return Prepared::parse(b.data(),b.size(),j)?0:1;}
''')
 executable=folder/'validate'
 subprocess.run(['clang++','-std=c++11','-I',str(Path.cwd()),str(validator),'-o',str(executable)],check=True)
 assert subprocess.run([str(executable),str(folder/'test.espjob')]).returncode==0
 for bad in [data[:-1],data+b'x',b'X'+data[1:],data[:80]+bytes(4)+data[84:]]:
  invalid=folder/'bad.espjob';invalid.write_bytes(bad)
  assert subprocess.run([str(executable),str(invalid)]).returncode!=0,'Invalid artifact accepted by ESP'
 print('PASS: server upload validator rejects truncation, wrong magic, trailing bytes and empty bands')

# Compile actual Windows bridge, including existing self-check and cloud checks.
s=Path('installers/esp32-printer-setup-v3.ps1').read_text(encoding='utf-8-sig')
cs=s.split("$sourceCode=@'\n",1)[1].split("\n'@",1)[0]
cs=cs.replace('__RECOVERY_SUPPORTED__','true').replace('__METADATA_SUPPORTED__','true').replace('__STATION_IP__','192.168.1.200').replace('__STATION_ID__',station).replace('__LOCAL_PORT__','19102').replace('__PRINTER_NAME_BASE64__','VGVzdA==')
extra=r'''
  byte[] prepared=CloudPrepared(pipeline);Need(System.Text.Encoding.ASCII.GetString(prepared,0,8)=="ESPJOB1\n"&&U16(prepared,8)==pipeline.Pages.Count&&prepared[12]==pipeline.Duplex,"Cloud header/options");
  Need(U32(prepared,80)==pipeline.Pages[0].Bands.Count,"Cloud band framing");
  var config=CloudJson<CloudConfig>(System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"station_id\":\"test\",\"token\":\"token\"}"));Need(config.schema==1&&config.station_id=="test","Cloud JSON parse");
  byte[] expected=(byte[])pipeline.Pages[0].Bands[0].Clone();int cloudStart=84;Need(U32(prepared,cloudStart)==expected.Length,"Cloud raster size");
  for(int i=0;i<expected.Length;i++)Need(prepared[cloudStart+4+i]==expected[i],"Cloud raster changed");
  Console.WriteLine("PASS: C# prepared format, duplex/copies, unchanged compressed bands, bounded JSON");
'''

# Replace only network boundary: test actual receipt persistence/retry/route code.
start=cs.index(' static CloudReceipt CloudRequestOnce(');end=cs.index(' static string CloudId(',start)
cs=cs[:start]+r'''
 static List<string> cloudIds=new List<string>(),cloudMethods=new List<string>();static bool loseResponse=true;
 static string[] fakeStates={"completed"};static int fakeIndex=0,fakeHttp=0;
 static CloudReceipt CloudRequestOnce(CloudConfig c,string method,string id,byte[] body,string hash,string title){
  Need(File.Exists(Path.Combine(Root,"cloud-job.txt")),"Receipt must precede upload");cloudIds.Add(id);cloudMethods.Add(method);
  if(loseResponse){loseResponse=false;throw new WebException("Lost upload response");}
  if(fakeHttp!=0){WebException e=new WebException("HTTP "+fakeHttp);e.Data["http"]=fakeHttp;throw e;}
  return new CloudReceipt{schema=1,station_id=c.station_id,client_job_id=id,sha256=hash,state=fakeStates[Math.Min(fakeIndex++,fakeStates.Length-1)]};
 }
'''+cs[end:]
extra+=r'''
  string emptyRoot=Path.Combine(Root,"empty-capture-check");Directory.CreateDirectory(emptyRoot);
  try{
   string empty=Path.Combine(emptyRoot,"old.capt"),full=Path.Combine(emptyRoot,"data.capt");
   File.WriteAllBytes(empty,new byte[0]);File.WriteAllBytes(full,new byte[]{1,2,3});
   File.WriteAllText(Path.Combine(emptyRoot,"pending.txt"),"retain");ArchiveEmptyCaptures(emptyRoot);
   Need(File.Exists(empty),"Pending receipt must retain empty capture");File.Delete(Path.Combine(emptyRoot,"pending.txt"));
   File.WriteAllText(Path.Combine(emptyRoot,"cloud-job.txt"),"retain");ArchiveEmptyCaptures(emptyRoot);
   Need(File.Exists(empty),"Cloud receipt must retain empty capture");File.Delete(Path.Combine(emptyRoot,"cloud-job.txt"));
   File.WriteAllText(empty+".progress","retain");ArchiveEmptyCaptures(emptyRoot);
   Need(File.Exists(empty),"Progress must retain empty capture");File.Delete(empty+".progress");ArchiveEmptyCaptures(emptyRoot);
   Need(!File.Exists(empty)&&File.Exists(full)&&new FileInfo(full).Length==3,"Only empty capture may retire");
   string[] archived=Directory.GetFiles(Path.Combine(emptyRoot,"Archived"));Need(archived.Length==1&&new FileInfo(archived[0]).Length==0,"Empty capture must be archived");
  }finally{Directory.Delete(emptyRoot,true);}
  Console.WriteLine("PASS: archive empty capture without replay; keep nonempty data, pending/cloud receipts and progress");
  CloudConfig cloud=new CloudConfig{schema=1,station_id="esp32-1051db78a8fc",token=new string('t',48)};
  CloudSend(cloud,parsed,Path.Combine(Root,"capture.capt"));
  Need(cloudIds.Count==2&&cloudIds[0]==cloudIds[1],"Dropped response changed identity");
  Need(CloudSelected(parsed,Path.Combine(Root,"capture.capt")),"Completed cloud retry must not route to LAN");
  Need(!CloudSelected(parsed,Path.Combine(Root,"new.capt")),"New job must prefer LAN");
  File.WriteAllText(Path.Combine(Root,"capture.capt"),"placeholder");
  Need(!File.Exists(Path.Combine(Root,"cloud-job.txt"))&&File.Exists(Path.Combine(Root,"cloud-completed.txt")),"Receipt finalization failed");
  Console.WriteLine("PASS: C# lost PUT response retries same ID, durable receipt, completed/new route selection");
  // Old receipt of another capture: the server decides; never resent, never STOPPED.
  CloudRetryMs=1;string receiptPath=Path.Combine(Root,"cloud-job.txt"),archiveDir=Path.Combine(Root,"Archived"),oldCapture=Path.Combine(Root,"old.capt");
  File.WriteAllText(Path.Combine(Root,"cloud.json"),"{\"schema\":1,\"station_id\":\"esp32-1051db78a8fc\",\"token\":\""+new string('t',48)+"\"}");
  string oldReceipt="client-"+new string('a',48)+"\n"+new string('b',64)+"\nold.capt";
  Func<string,int> archivedCount=delegate(string state){return Directory.Exists(archiveDir)?Directory.GetFiles(archiveDir,"cloud-"+state+"-*cloud-job.txt").Length:0;};
  foreach(string running in new string[]{"queued","printing","waiting_printer","paused"}){
   File.WriteAllText(receiptPath,oldReceipt);fakeStates=new string[]{running};fakeIndex=0;
   Need(!SettleCloudReceipt()&&File.ReadAllText(receiptPath)==oldReceipt,"Running old job must keep receipt: "+running);
  }
  foreach(int code in new int[]{401,403,409}){fakeHttp=code;Need(!SettleCloudReceipt()&&File.Exists(receiptPath),"HTTP "+code+" must keep receipt");}
  foreach(int code in new int[]{404,410}){fakeHttp=code;File.WriteAllText(oldCapture,"old");File.WriteAllText(receiptPath,oldReceipt);
   Need(SettleCloudReceipt()&&!File.Exists(receiptPath)&&!File.Exists(oldCapture),"Missing old job must archive receipt and capture: "+code);}
  fakeHttp=0;Need(archivedCount("missing")==2&&Directory.GetFiles(archiveDir,"cloud-missing-*old.capt").Length==2,"Archive must keep old capture");
  foreach(string ended in new string[]{"failed","cancelled","uncertain"}){File.WriteAllText(receiptPath,oldReceipt);fakeStates=new string[]{ended};fakeIndex=0;
   Need(SettleCloudReceipt()&&!File.Exists(receiptPath)&&archivedCount(ended)==1,"Ended old job must archive: "+ended);}
  File.WriteAllText(receiptPath,oldReceipt);fakeStates=new string[]{"completed"};fakeIndex=0;
  Need(SettleCloudReceipt()&&File.ReadAllText(Path.Combine(Root,"cloud-completed.txt"))==oldReceipt,"Completed old job must finalize");
  File.Move(Path.Combine(Root,"cloud.json"),Path.Combine(Root,"cloud.off"));File.WriteAllText(receiptPath,oldReceipt);
  Need(SettleCloudReceipt()&&archivedCount("unverifiable")==1,"No credential: archive, never resend");File.Move(Path.Combine(Root,"cloud.off"),Path.Combine(Root,"cloud.json"));
  // New job behind a running receipt waits, then takes LAN (not cloud) once it ends.
  File.WriteAllText(receiptPath,oldReceipt);fakeStates=new string[]{"printing","printing","completed"};fakeIndex=0;cloudMethods.Clear();
  Need(!CloudSelected(parsed,Path.Combine(Root,"next.capt"))&&!File.Exists(receiptPath)&&cloudMethods.Count==3&&!cloudMethods.Contains("PUT"),"New job must wait then route normally");
  // Server ends this job: archive its receipt, return without STOPPED or resend.
  foreach(string ended in new string[]{"cancelled","failed","uncertain"}){
   fakeStates=new string[]{ended};fakeIndex=0;cloudMethods.Clear();string capture=Path.Combine(Root,"ended-"+ended+".capt");
   CloudSend(cloud,parsed,capture);Need(!File.Exists(receiptPath)&&cloudMethods.Count==1&&File.ReadAllText(capture+".progress").Contains("not resent"),"Ended cloud job must not stop bridge: "+ended);
  }
  fakeHttp=409;CloudSend(cloud,parsed,Path.Combine(Root,"rejected.capt"));fakeHttp=0;Need(!File.Exists(receiptPath)&&archivedCount("rejected")==1,"Rejected upload must end without resend");
  Console.WriteLine("PASS: C# old receipt settled by server state (running/auth kept, ended/404/410/no credential archived with capture), ended or rejected job never stops bridge or resends");
'''

cs=cs.replace('  Console.WriteLine("PASS: parser,',extra+'  Console.WriteLine("PASS: parser,')
with tempfile.TemporaryDirectory() as tmp:
 f=Path(tmp)/'bridge.cs';f.write_text(cs);exe=Path(tmp)/'bridge.exe'
 subprocess.run(['/opt/homebrew/bin/mcs','-warnaserror+','-r:System.Runtime.Serialization','-out:'+str(exe),str(f)],check=True)
 subprocess.run(['/opt/homebrew/bin/mono',str(exe),'--self-test'],check=True,timeout=30)
print('PASS: client configuration validation, ACL mode, unresolved credential replacement guard')
