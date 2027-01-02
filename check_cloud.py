"""Run host-side CAPT engine simulation: python3 check_cloud.py (requires C++11 compiler)."""
from pathlib import Path
import subprocess
import tempfile
import shutil
import sys
from prepare_cloud_job import self_test

self_test()
source = Path('station/cloud_print.h').read_text()
assert 'static const char *cloudOrigin="https://quanly.lophocbinhminh.com";' in source, 'Wrong production cloud origin'
assert 'quanly.lophochinhminh.com' not in Path('station/station.ino').read_text(), 'Stale cloud domain in device UI'
# Wedged printer (bulk NAK, reset STALL) only clears by power-cycle: tell the operator after 2 min.
assert 'wedged=uint32_t(millis()-recoveryAt)>=120000' in source and 'wedged?"printer_power_cycle":"capt_transport"' in source
assert "printer_power_cycle:'" in Path('station/station.ino').read_text()
# Cloud claims up to Prepared::Limit (7 MiB); IPP spool stays 4 MiB; heartbeat reports PSRAM headroom.
assert '\\"max_bytes\\":7340032' in source and 'bytes<=Prepared::Limit' in source
assert Path('station/ipp_server.h').read_text().count('Prepared::SpoolLimit') == 2 and 'Prepared::Limit' not in Path('station/ipp_server.h').read_text()
assert '\\"psram_free\\":"+heap_caps_get_free_size(MALLOC_CAP_SPIRAM)+",\\"psram_largest\\":"+heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM)' in Path('station/firmware_update.h').read_text()
# Compile the production engine unchanged, replacing USB/network calls with a fake printer.
engine = source[source.index('static bool cloudPrint('):source.index('static void cloudTask(')]
harness = r'''
#include "station/prepared_job.h"
#include "station/capt_status.h"
#include "station/print_recovery.h"
#include <cassert>
#include <cstdio>
#include <algorithm>
#include <initializer_list>
using std::min;
static unsigned decoded=0, started=0, exiting=0, submitted=0, completed=0, reservations=0, releases=0;
static bool rejectPaper=false,processing=true;
static bool cloudTracking=false,cloudPreflight=false,cloudCompletingDuplex=false,cloudMisprintSeen=false,cloudMisprintHalt=false;static PrintRecovery::Checkpoint cloudRecovery;
static uint8_t cloudBuffer[4096];
static int cloudLock=0,jobLock=0;
#define portENTER_CRITICAL(x) (void)(x)
#define portEXIT_CRITICAL(x) (void)(x)
static struct { unsigned submitted; } cloudView;
static struct {char state[24];} currentJob;
static bool cancelled=false,catchUp=false,failRead=false,holdCompletion=false;
static uint32_t tick=0,rasterTick=0,exitTick=0;static unsigned stallWaits=0,stallAt=0,sheetFlag=0;static bool holdExit=false;
static uint32_t millis(){return tick;}
static std::vector<std::vector<int32_t>> timing;static unsigned holds=0;
static void captEvent(char k,std::initializer_list<int32_t> v={},const char* =nullptr){if(k=='t'){timing.emplace_back(v);return;}if(k=='h'){++holds;return;}assert(k=='w');++stallWaits;}
// Timed duplex engine for pre-staging: a back starts F after E0A7 or P after the
// previous front leaves, prints I, returns R later as the front (its data must be
// fired by then), which leaves I later and completes C after that.
static bool model=false;static uint32_t I=2500,R=1000,C=1000,P=500,F=1500,pollTick=0,late=0;
static std::vector<uint32_t> fired;static const uint32_t never=0xffffffffu;
struct Times{uint32_t start,exit,done;};
static std::vector<Times> engineTimes(){
 std::vector<Times> t(fired.size(),Times{never,never,never});uint32_t out=0;
 for(size_t b=0;b<fired.size();b+=2){
  uint32_t s=std::max(fired[b]+F,b?out+P:0u);t[b].start=s;t[b].exit=s+I;
  if(b+1==fired.size()){assert(tick<s+I+R);break;}
  uint32_t back=s+I+R;assert(fired[b+1]<=back);
  t[b].done=t[b+1].start=back;t[b+1].exit=back+I;t[b+1].done=back+I+C;out=t[b+1].exit;
 }
 return t;
}
static void sync(){if(!model)return;started=exiting=completed=0;for(auto &x:engineTimes()){started+=x.start<=tick;exiting+=x.exit<=tick;completed+=x.done<=tick;}}
// 26/12: no front raster while any front prints; a new sheet's back at most one
// 50 ms hold poll (+1 band) after the front in the path started.
static void rasterCheck(){
 sync();auto t=engineTimes();
 for(unsigned f=2;f<=submitted;f+=2)if(t[f-1].start<=tick&&tick<t[f-1].exit){assert(sheetFlag!=2&&f==submitted);late=std::max(late,tick-t[f-1].start);}
}
static char failureStage[24]={};static unsigned failureSide=0,failurePage=0,failureBand=0,failureOffset=0,failureExpected=0,rasterCalls=0,rasterFailAt=0;
static bool cloudPrintFailed(const char *stage,unsigned side,unsigned page,unsigned band=0,unsigned offset=0,unsigned expected=0){strncpy(failureStage,stage,23);failureSide=side;failurePage=page;failureBand=band;failureOffset=offset;failureExpected=expected;return false;}
static unsigned waits=0,previousSessionWaits=0;
static void cloudState(const char *,const char * = "",const char *reason = "") {if(!strcmp(reason,"previous_session"))++previousSessionWaits;}
#define pdMS_TO_TICKS(x) (x)
static void vTaskDelay(unsigned){++waits;if(catchUp)decoded=started=submitted=completed=0;else cancelled=true;}
static std::vector<int> flags;
static void cloudHeartbeat(){}
static void jobPrinterSession(unsigned){}
static void captSelectPaper(unsigned n){assert(n==1);}
static bool cloudCheckpoint(){return !cancelled;}
static void cloudPut16(uint8_t *p,unsigned n){p[0]=n;p[1]=n>>8;}
static void cloudPut32(uint8_t *p,uint32_t n){cloudPut16(p,n);cloudPut16(p+2,n>>16);}
static bool cloudCounters(unsigned *c){if(model){tick+=pollTick;sync();}c[0]=decoded;c[1]=started;c[2]=exiting;c[3]=completed;cloudPut16(cloudBuffer+12,processing&&decoded!=completed?0x80:0);return !failRead;}
static bool cloudWait(unsigned index,unsigned target,unsigned,bool=false){
 if(model&&index){for(uint32_t end=tick+60000;;tick+=200){sync();if((index==2?exiting:completed)>=target)return true;if(tick>=end)return false;}}
 // Printing can start while raster memory remains occupied. Only page_out
 // permits reusing either slot; fake completion remains independently behind.
 if(index==2){assert(target<=submitted);if(holdExit&&target>exiting)return false;tick+=exitTick;exiting=target;return true;}
 if(index==0){assert(decoded==target);return true;}
 assert(index==3 && target<=submitted);if(stallWaits)stallAt=stallAt?stallAt:rasterCalls;if(holdCompletion&&target>completed)return false;completed=target;exiting=std::max(exiting,target);return true;
}
static bool cloudInfo(unsigned,unsigned,unsigned){return true;}
static bool cloudCommand(unsigned op,const uint8_t *p=nullptr,size_t n=0,bool reply=true){
 memset(cloudBuffer,0,sizeof(cloudBuffer));cloudPut16(cloudBuffer+2,6);cloudBuffer[5]=1;
 if(op==0xA1A1){cloudPut16(cloudBuffer+2,8);cloudPut16(cloudBuffer+6,0x2A94);}
 if(op==0xA2A0){++reservations;cloudPut16(cloudBuffer+2,8);cloudPut16(cloudBuffer+6,7);}
 if(op==0xE0A5)decoded=started=exiting=submitted=completed=0;
 if(op==0xE1A9){assert(n==8 && p[0]==2 && p[1]==1);if(rejectPaper)return false;}
 // 26/12: a new sheet's raster streamed while the previous sheet printed.
 if(op==0xD0A9){sheetFlag=p[9]&6;sync();assert(n==64 && !reply);flags.push_back(sheetFlag);
  if(model)assert(submitted+1-completed<=(sheetFlag==2?2u:3u));else assert(decoded-completed<2 && (sheetFlag==2||exiting>=submitted));}
 if(op==0xC0A0){assert(n && !reply);if(model)rasterCheck();else assert(sheetFlag==2||started<=exiting);tick+=rasterTick;if(++rasterCalls==rasterFailAt)return false;}
 if(op==0xC0A4)++decoded;
 if(op==0xE0A7){++submitted;if(model){fired.push_back(tick);sync();}else started=submitted;assert(Prepared::u16(p)==submitted);}
 if(op==0xE0A9){sync();assert(completed==submitted);++releases;}
 return true;
}
'''
main = r'''
int main(){
 uint8_t parameters[64]={};std::vector<uint8_t> band(10000,0x33);
 Prepared::Job j;j.pages={ {parameters,{{band.data(),band.size()}}}, {parameters,{{band.data(),1}}}, {parameters,{{band.data(),1}}} };
 j.plan={{1,4},{0,2},{2,0}};
 // A new session never inherits the previous session's misprint halt.
 cloudMisprintSeen=cloudMisprintHalt=true;
 assert(cloudPrint(j));assert(reservations==1 && releases==1 && decoded==3 && completed==3);assert(!cloudMisprintSeen&&!cloudMisprintHalt);
 assert((flags==std::vector<int>{4,2,0}));assert(cloudView.submitted==3);
 decoded=started=submitted=completed=reservations=releases=0;rejectPaper=true;
 assert(!cloudPrint(j));assert(reservations==1 && releases==0 && decoded==0);
 decoded=started=submitted=completed=reservations=releases=0;rejectPaper=false;flags.clear();
 assert(cloudPrint(j,2));assert(decoded==1 && completed==1 && reservations==1 && releases==1);
 assert((flags==std::vector<int>{0}));assert(cloudView.submitted==3);
 // Long duplex job keeps both faces available, but never admits a third
 // unfinished impression even when started/page_out advance early.
 j.plan={{0,4},{1,2},{0,4},{1,2},{0,4},{1,2},{0,4},{1,2}};
 decoded=started=submitted=completed=reservations=releases=0;
 assert(cloudPrint(j));assert(decoded==8&&completed==8&&started==8&&exiting==8);
 decoded=started=exiting=submitted=completed=reservations=releases=0;flags.clear();holdCompletion=true;
 assert(!cloudPrint(j));assert(decoded==2&&submitted==2&&flags.size()==2&&releases==0);
 assert(!strcmp(failureStage,"pipeline_wait")&&failureSide==3&&failureExpected==1);
 holdCompletion=false;decoded=started=exiting=submitted=completed=reservations=releases=0;
 // A partial raster failure records its exact face/band/chunk and never retries.
 rasterCalls=0;rasterFailAt=2;assert(!cloudPrint(j));
 assert(!strcmp(failureStage,"raster")&&failureSide==1&&failurePage==1&&failureBand==1&&failureOffset==4092);
 assert(rasterCalls==2&&decoded==0&&submitted==0&&releases==0);rasterFailAt=0;
 decoded=started=exiting=submitted=completed=reservations=releases=0;
 j.plan={{1,4},{0,2},{2,0}};
 // Old session drains without any USB disconnect: wait, then submit once.
 decoded=4;started=3;completed=2;submitted=reservations=releases=0;flags.clear();catchUp=true;
 assert(cloudPrint(j));assert(waits==1&&previousSessionWaits==1&&reservations==1&&releases==1);
 assert((flags==std::vector<int>{4,2,0}));assert(!cloudPreflight);
 // Operator can cancel while old counters remain unfinished; send no raster/reservation.
 decoded=4;started=3;completed=2;submitted=reservations=releases=0;flags.clear();catchUp=false;
 assert(!cloudPrint(j));assert(cancelled&&cloudPreflight&&reservations==0&&flags.empty());
 // Preflight transport failure remains safe to retry without a new USB epoch.
 cancelled=false;failRead=true;assert(!cloudPrint(j));assert(cloudPreflight&&reservations==0);
 failRead=false;decoded=started=completed=0;assert(cloudPrint(j));assert(reservations==1&&releases==1);
 // Cleared buffer may retain unequal historical counters; do not lock the next job.
 cancelled=false;processing=false;decoded=4;started=3;completed=2;submitted=reservations=releases=0;catchUp=true;
 // Fake fresh-session initialization resets counters, as Canon GoOnline(page 0) does.
 unsigned oldWaits=waits;assert(cloudPrint(j));assert(waits==oldWaits&&reservations==1&&releases==1);
 // Back side started but not moving: stop streaming the front at a band
 // boundary after 10 s and wait in the status loop, then finish the page.
 std::vector<std::pair<const uint8_t*,size_t>> bands(20,{band.data(),1});
 Prepared::Job s;s.pages={{parameters,{}}};for(auto b:bands)s.pages[0].bands.push_back({b.first,b.second});s.plan={{0,4},{0,2}};
 decoded=started=exiting=submitted=completed=reservations=releases=rasterCalls=0;processing=true;catchUp=false;cancelled=false;rasterTick=1000;
 assert(cloudPrint(s));assert(stallWaits==1&&stallAt==30&&completed==2&&releases==1);rasterTick=0;
 // Previous sheet never leaves: stop before the next sheet's parameters/raster.
 s.plan={{0,4},{0,2},{0,4},{0,2}};decoded=started=exiting=submitted=completed=reservations=releases=rasterCalls=0;flags.clear();holdExit=true;
 assert(!cloudPrint(s));assert(!strcmp(failureStage,"sheet_out_wait")&&failureSide==3&&failureExpected==2&&flags.size()==2&&rasterCalls==40);
 // Simplex: each page waits for the previous page out too (asserted at D0A9/C0A0).
 holdExit=false;s.plan={{0,0},{0,0},{0,0}};decoded=started=exiting=submitted=completed=reservations=releases=0;flags.clear();
 assert(cloudPrint(s)&&completed==3&&releases==1);
 // Gap measurement: each E0A7 logs (side, admission wait, raster, C0A4..E0A7);
 // only the new sheet (side 3) carries the page_out wait, fronts send at once.
 s.plan={{0,4},{0,2},{0,4},{0,2}};decoded=started=exiting=submitted=completed=reservations=releases=0;flags.clear();timing.clear();
 rasterTick=1;exitTick=3000;unsigned stalls=stallWaits;assert(cloudPrint(s)&&completed==4&&stallWaits==stalls);rasterTick=exitTick=0;
 assert(timing.size()==4);for(unsigned i=0;i<4;++i)assert(timing[i].size()==4&&timing[i][0]==int(i+1)&&timing[i][2]==20&&timing[i][3]==0);
 assert(timing[0][1]==0&&timing[1][1]==0&&timing[2][1]==3000&&timing[3][1]==0);
 // Pre-staging on the timed engine: each new back is fired before the front in
 // the path leaves, so sheets follow at the engine's own P (was ~3 s).
 Prepared::Job d;d.pages={{parameters,{}}};for(int i=0;i<100;++i)d.pages[0].bands.push_back({band.data(),1});
 for(int k=0;k<6;++k){d.plan.push_back({0,4});d.plan.push_back({0,2});}
 auto run=[&](uint32_t complete){model=true;C=complete;fired.clear();late=holds=0;decoded=started=exiting=submitted=completed=reservations=releases=rasterCalls=0;flags.clear();
  rasterTick=8;pollTick=10;bool ok=cloudPrint(d);rasterTick=pollTick=0;model=false;return ok&&completed==12&&releases==1;};
 assert(run(1000)&&holds==0&&late==0);
 auto t=engineTimes();for(unsigned k=1;k<6;++k)assert(t[2*k].start-t[2*k-1].exit==P);
 // Slow exit-to-complete: the front starts mid pre-stage; the rest is held until
 // it is out (no streaming through it), and the job still finishes.
 assert(run(2500)&&holds>0&&late>0&&late<=60);
 puts("PASS: production cloud engine, duplex order, pipeline, one reservation/release, no retry on failure, band-boundary stall wait, new sheet only after previous sheet out, per-side gap timing, duplex pre-stage 0.5 s pick gap with front-start hold");
}
'''
compiler = shutil.which('clang++') or shutil.which('g++')
assert compiler, 'C++11 compiler required'
flags = ['-std=c++11', '-I', str(Path.cwd())]
if sys.platform == 'darwin':
    compiler = '/Library/Developer/CommandLineTools/usr/bin/clang++'
    flags += ['-isysroot', '/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk']
with tempfile.TemporaryDirectory() as folder:
    cpp = Path(folder, 'engine.cpp')
    cpp.write_text(harness + engine + main)
    binary = str(Path(folder, 'engine'))
    subprocess.run([compiler, *flags, str(cpp), '-o', binary], check=True)
    subprocess.run([binary], check=True)
    control = str(Path(folder, 'control'))
    subprocess.run([compiler, *flags, 'check_job_control.cpp', '-o', control], check=True)
    subprocess.run([control], check=True)
    recovery = str(Path(folder, 'recovery'))
    subprocess.run([compiler, *flags, 'check_print_recovery.cpp', '-o', recovery], check=True)
    subprocess.run([recovery], check=True)
    binary = str(Path(folder, 'parser'))
    subprocess.run([compiler, *flags, 'check_prepared.cpp', '-o', binary], check=True)
    subprocess.run([binary], check=True)

# Exercise actual command reassembly, including the real 6+54-byte error reply.
exchange = source[source.index('static bool captExchange('):source.index('static bool cloudCommand(')]
exchange_harness = r'''
#include "station/prepared_job.h"
#include "station/capt_status.h"
#include <cassert>
#include <cstdio>
#include <vector>
#include <cstring>
static std::vector<uint8_t> reply;
static size_t offset=0, fragmentSize=6;
static void captRecordFrame(const uint8_t *,size_t){}
static void cloudPut16(uint8_t *p,unsigned v){p[0]=v;p[1]=v>>8;}
static bool cloudTransfer(uint8_t *p,int capacity,bool input,int &received,uint32_t owner){
 assert(owner==123);
 if(!input){offset=0;received=0;return true;}
 size_t n=offset==0?fragmentSize:reply.size()-offset;
 if(!n||n>size_t(capacity))return false;
 memcpy(p,reply.data()+offset,n);offset+=n;received=n;return true;
}
'''
exchange_main = r'''
int main(){
 uint8_t out[80];reply.assign(60,0);reply[0]=0xa8;reply[1]=0xa0;reply[2]=60;reply[6]=8;
 for(fragmentSize=1;fragmentSize<60;++fragmentSize){assert(captExchange(out,sizeof(out),123,0xA0A8));assert(offset==60&&out[6]==8);}
 reply[2]=59;fragmentSize=6;assert(!captExchange(out,sizeof(out),123,0xA0A8));
 reply[2]=60;reply[0]=0xa1;assert(!captExchange(out,sizeof(out),123,0xA0A8));
 reply[0]=0xa8;reply[4]=128;assert(!captExchange(out,sizeof(out),123,0xA0A8));
 puts("PASS: production CAPT reassembly, all splits, mismatched size/opcode, rejected reply");
}
'''
with tempfile.TemporaryDirectory() as folder:
    cpp = Path(folder, 'exchange.cpp')
    cpp.write_text(exchange_harness + exchange + exchange_main)
    binary = str(Path(folder, 'exchange'))
    subprocess.run([compiler, *flags, str(cpp), '-o', binary], check=True)
    subprocess.run([binary], check=True)
    binary = str(Path(folder, 'status'))
    subprocess.run([compiler, *flags, 'check_capt_status.cpp', '-o', binary], check=True)
    subprocess.run([binary], check=True)

# Production fault wait keeps the CAPT session alive; no reserve/replay on ready.
fault_engine=source[source.index('static bool cloudCounters('):source.index('static bool cloudWait(')]
fault_harness=r'''
#include "station/prepared_job.h"
#include "station/capt_status.h"
#include "station/print_recovery.h"
#include "station/job_control.h"
#include <cassert>
#include <cstring>
#include <cstdio>
#include <initializer_list>
static uint8_t cloudBuffer[4096];static int cloudLock=0,jobLock=0;
#define portENTER_CRITICAL(x) (void)(x)
#define portEXIT_CRITICAL(x) (void)(x)
#define pdMS_TO_TICKS(x) (x)
static struct {unsigned completed;} cloudView;
static PrintRecovery::Checkpoint cloudRecovery;static bool cloudTracking=true,cloudCompletingDuplex=false,cloudMisprintSeen=false,cloudMisprintHalt=false;
static void captEvent(char,std::initializer_list<int32_t> ={},const char* =nullptr){assert(false);}
static struct {bool value=false;bool load(){return value;}} ippBusy;
static uint32_t cloudFaultTime=0,tick=0;
static uint32_t millis(){return tick;}
static PrintControl::Job currentJob;
static PrintControl::Job jobSnapshot(){return currentJob;}
static void jobProgress(unsigned,unsigned n){currentJob.completed=n;}
static void jobRecoveryProgress(const PrintRecovery::Checkpoint &p){currentJob.completed=p.confirmed;}
static void cloudState(const char *,const char * = "",const char * = ""){}
static void cloudHeartbeat(){}
static bool cancelOnWait=false,latched=false,rejectClear=false,latchedJam=false,errorOnly=false,busy=false;
static bool cloudPollPaper(){return true;}
static int captPaperPresent(unsigned n){assert(n==1);return 1;}
static unsigned queries=0,serviceQueries=0,errorClears=0,misprintClears=0;
static struct {unsigned load(){return 1;}} printerEpoch;
static void vTaskDelay(unsigned n){tick+=n;if(cancelOnWait)strcpy(currentJob.request,"cancel_requested");}
static void put16(uint8_t *p,unsigned n){p[0]=n;p[1]=n>>8;}
static bool cloudCommand(unsigned op){
 if(op==0xA2A2){++serviceQueries;return true;}
 if(op==0xE0A2){assert(queries>=4);++errorClears;if(!rejectClear)errorOnly=false;return !rejectClear;}
 if(op==0xE0A3){assert(queries>=4);++misprintClears;if(!rejectClear)latched=false;return !rejectClear;}
 assert(op==0xA0A8);memset(cloudBuffer,0,sizeof(cloudBuffer));put16(cloudBuffer+2,60);
 ++queries;
 if(queries==1)cloudBuffer[6]=8; // Service fault also waits, retaining session.
 if(queries==2)put16(cloudBuffer+16,0x100);
 if(queries==3)put16(cloudBuffer+16,0x4000);
 if(queries==4)put16(cloudBuffer+12,0x4000);
 if(latched){put16(cloudBuffer+12,0x4000);put16(cloudBuffer+16,Prepared::u16(cloudBuffer+16)|0x80|(latchedJam?0x100:0));}
 for(int i=0;i<4;++i)put16(cloudBuffer+18+i*2,2);
 if(errorOnly)cloudBuffer[13]=0x01;if(busy)put16(cloudBuffer+20,3);
 return true;
}
'''
fault_main=r'''
int main(){
 cloudRecovery.begin("job",{4,2,0},1);cloudRecovery.started=true;currentJob.begin("job","cloud",true);currentJob.total=3;
 unsigned c[4];assert(cloudCounters(c));assert(queries==5&&serviceQueries==1&&tick==800&&cloudFaultTime==800);
 assert(currentJob.completed==2&&cloudRecovery.confirmed==2&&!strcmp(currentJob.state,"printing"));
 // A good sensor response must not erase a wait for an unfinished CAPT session.
 strcpy(currentJob.state,"waiting_printer");assert(cloudCounters(c));assert(!strcmp(currentJob.state,"waiting_printer"));
 // Captured post-jam flags: paper request + JAM + misprint, cover closed.
 // JAM remains latched until ClearErrorMisprint; waiting for JAM=false deadlocks.
 currentJob.printerSession=7;currentJob.sessionEpoch=1;latched=true;latchedJam=true;
 queries=10;assert(cloudCounters(c));assert(queries==12);
 assert(errorClears==1&&misprintClears==1&&currentJob.completed==2);
 // Rejected acknowledgement cannot produce a false Ready or replay.
 latched=true;rejectClear=true;assert(!cloudCounters(c));assert(errorClears==2&&misprintClears==1);
 latched=false;rejectClear=false;
 // Latched ClearError bit (not blocking): none while a sheet is in the path,
 // at most one E0A2 per episode across calls, re-armed after the bits drop.
 assert(cloudCounters(c));errorOnly=busy=true;unsigned clears=errorClears;assert(cloudCounters(c)&&errorClears==clears);
 busy=false;rejectClear=true;assert(!cloudCounters(c)&&errorClears==clears+1);rejectClear=false;
 assert(cloudCounters(c)&&cloudCounters(c)&&errorClears==clears+1);
 errorOnly=false;assert(cloudCounters(c));errorOnly=true;assert(cloudCounters(c)&&errorClears==clears+2&&!errorOnly);
 // AirPrint uses LAN source for existing server controls but shares this counter engine.
 strcpy(currentJob.source,"lan");ippBusy.value=true;currentJob.completed=0;queries=10;
 assert(cloudCounters(c)&&currentJob.completed==2);ippBusy.value=false;strcpy(currentJob.source,"cloud");
 queries=serviceQueries=0;cancelOnWait=true;assert(!cloudCounters(c));assert(queries==1&&currentJob.stopping());
 puts("PASS: production cloud service/jam/cover/paper wait, ready in same session, preserved progress, cancellation during fault");
}
'''
with tempfile.TemporaryDirectory() as folder:
    cpp=Path(folder,'fault.cpp');cpp.write_text(fault_harness+fault_engine+fault_main)
    binary=str(Path(folder,'fault'))
    subprocess.run([compiler,*flags,str(cpp),'-o',binary],check=True)
    subprocess.run([binary],check=True)

# Production counter wait: a started sheet with no fault flag is a pause, not a timeout.
wait_engine=source[source.index('static bool cloudWait('):source.index('static bool cloudInfo(')]
wait_harness=r"""
#include <cassert>
#include <cstdint>
#include <cstring>
#include <cstdio>
#include <initializer_list>
#define pdMS_TO_TICKS(x) (x)
static uint32_t tick=0,cloudFaultTime=0,doneAt=0,pauses=0;static unsigned startedSheets=3;static char reason[24];static bool cloudMisprintHalt=false;
static uint32_t millis(){return tick;}
static void vTaskDelay(unsigned n){tick+=n;}
static void cloudHeartbeat(){}
static void cloudState(const char *,const char * ="",const char *r=""){strcpy(reason,r);}
static void captEvent(char k,std::initializer_list<int32_t> ={},const char* =nullptr){assert(k=='p');++pauses;}
static bool cloudCounters(unsigned *c){c[0]=4;c[1]=startedSheets;c[2]=2;c[3]=doneAt&&tick>=doneAt?3:2;return true;}
"""
wait_main=r"""
int main(){
 doneAt=100000;assert(cloudWait(3,3,60000)&&tick==100000&&pauses==1&&!reason[0]);
 tick=0;doneAt=0;assert(!cloudWait(3,3,60000)&&tick==300000&&pauses==2&&!strcmp(reason,"printer_paused"));
 tick=0;startedSheets=2;assert(!cloudWait(3,3,60000)&&tick==60000&&pauses==2);
 puts("PASS: production cloudWait extends once for a paused sheet in progress, not for an idle engine");
}
"""
with tempfile.TemporaryDirectory() as folder:
    cpp=Path(folder,'wait.cpp');cpp.write_text(wait_harness+wait_engine+wait_main)
    binary=str(Path(folder,'wait'))
    subprocess.run([compiler,*flags,str(cpp),'-o',binary],check=True)
    subprocess.run([binary],check=True)

# Misprint halt (Máy 1 27/12 job_ab49ca99): production cloudCounters + cloudWait +
# cloudResetInterruptedSession on a timed fake printer replaying that chain.
chain_engine=source[source.index('static bool cloudCounters('):source.index('static bool cloudInfo(')]+source[source.index('static bool cloudResetInterruptedSession('):source.index('static bool cloudPrint(')]
chain_harness=r"""
#include "station/prepared_job.h"
#include "station/capt_status.h"
#include "station/print_recovery.h"
#include "station/job_control.h"
#include <atomic>
#include <cassert>
#include <cstring>
#include <cstdio>
#include <initializer_list>
#include <string>
static uint8_t cloudBuffer[4096];static int cloudLock=0,jobLock=0;
#define portENTER_CRITICAL(x) (void)(x)
#define portEXIT_CRITICAL(x) (void)(x)
#define pdMS_TO_TICKS(x) (x)
static struct {unsigned completed;} cloudView;
static PrintRecovery::Checkpoint cloudRecovery;
static bool cloudTracking=true,cloudCompletingDuplex=false,cloudMisprintSeen=false,cloudMisprintHalt=false;
static struct {bool load(){return false;}} ippBusy;
static uint32_t cloudFaultTime=0,tick=0;
static uint32_t millis(){return tick;}
static PrintControl::Job currentJob;
static PrintControl::Job jobSnapshot(){return currentJob;}
static void jobProgress(unsigned,unsigned n){currentJob.completed=n;}
static void jobRecoveryProgress(const PrintRecovery::Checkpoint &p){currentJob.completed=p.confirmed;}
static void jobPrinterSession(unsigned n){currentJob.printerSession=n;}
static std::string reasons;static unsigned pauses=0,halts=0,clears=0;
static void cloudState(const char *,const char * ="",const char *r=""){reasons+=r;reasons+=' ';}
static void cloudHeartbeat(){}
static void captEvent(char k,std::initializer_list<int32_t> v={},const char* =nullptr){if(k=='p')++pauses;else{assert(k=='m'&&v.size()==4&&v.begin()[1]==3&&v.begin()[3]==2);++halts;}}
static std::atomic<unsigned> printerEpoch{1};
static struct {bool connected=true,responsive=true,recovering=false;} usb;
static decltype(usb) readUSB(){return usb;}
static bool cloudPollPaper(bool=false){return true;}
static int captPaperPresent(unsigned n){assert(n==1);return 1;}
static void vTaskDelay(unsigned n){tick+=n;}
static void put16(uint8_t *p,unsigned n){p[0]=n;p[1]=n>>8;}
// Counters frozen at 3/3/2/2 (side 3 = early-sent back of sheet 2 started);
// engine bits 0x84, 0x04 at 2 s, 0 at 3 s; frame[13]=0x02; misprint at 4 s
// until E0A3. fault: another flag from 4 s to 64 s; moveAt: side 4 decodes.
static bool misprint=false,cleaned=false,errorBit=true,withMisprint=true;static unsigned fault=0,moveAt=0;
static bool cancelCapt(unsigned owner,bool report){assert(owner==42&&!report);cleaned=true;return true;}
static const unsigned CloudOwner=42;
static bool cloudCommand(unsigned op,const uint8_t * =nullptr,size_t =0){
 memset(cloudBuffer,0,sizeof(cloudBuffer));put16(cloudBuffer+2,6);
 if(op==0xE0A2){++clears;errorBit=false;return true;}
 if(op==0xE0A3){++clears;misprint=false;return true;}
 if(op==0xA2A0){put16(cloudBuffer+2,8);put16(cloudBuffer+6,9);}
 if(op!=0xA0A8){assert(op==0xA2A0||op==0xA3A2);return true;}
 put16(cloudBuffer+2,60);if(cleaned)return true; // verified empty session
 if(withMisprint&&tick>=4000&&tick<4200)misprint=true;
 bool other=fault&&tick>=4000&&tick<64000;
 cloudBuffer[12]=tick<2000?0x84:tick<3000?0x04:0;cloudBuffer[13]=(errorBit&&tick>=2000?2:0)|(other&&fault==0x40?0x40:0);
 put16(cloudBuffer+16,(misprint?0x80:0)|(other&&fault!=0x40?fault:0));
 unsigned c[4]={moveAt&&tick>=moveAt?4u:3u,3,2,2};for(int i=0;i<4;++i)put16(cloudBuffer+18+i*2,c[i]);
 return true;
}
static void reset(){tick=cloudFaultTime=0;misprint=cleaned=false;errorBit=withMisprint=true;fault=moveAt=0;pauses=halts=clears=0;reasons.clear();
 cloudTracking=true;cloudMisprintSeen=cloudMisprintHalt=false;
 cloudRecovery.begin("job",{4,2,4,2},1);cloudRecovery.started=true;
 currentJob.begin("job","cloud",true);currentJob.total=4;currentJob.printerSession=7;currentJob.sessionEpoch=1;}
static bool has(const char *r){return reasons.find(r)!=std::string::npos;}
"""
chain_main=r"""
int main(){
 // Misprint at 4 s, E0A2/E0A3 clear the flag, engine stays stopped: decode_wait
 // fails 30 s after the halt (was 20 s + 240 s printer_paused).
 reset();assert(!cloudWait(0,4,20000,true));
 assert(halts==1&&pauses==0&&clears==2&&!misprint&&tick==34000&&!has("printer_paused"));
 // Cleanup at once (was 120 s sheet_in_path), replay from the confirmed sheet 2.
 cloudTracking=false;uint32_t at=tick;
 assert(cloudResetInterruptedSession()&&cleaned&&tick==at&&!has("sheet_in_path"));
 assert(cloudRecovery.confirmed==2&&cloudRecovery.restart(1,true)&&cloudRecovery.base==2);
 // Cold engine, no misprint: unchanged 20 s + 4 min pause, then 120 s in-path wait.
 reset();withMisprint=false;assert(!cloudWait(0,4,20000,true));
 assert(halts==0&&pauses==1&&tick==260000&&has("printer_paused"));
 cloudTracking=false;at=tick;assert(cloudResetInterruptedSession()&&cleaned&&tick==at+120000&&has("sheet_in_path"));
 // Misprint, then the printer moves on by itself within 30 s: no failure.
 reset();moveAt=20000;assert(cloudWait(0,4,20000,true)&&halts==0&&pauses==0&&tick==20000);
 // Counters moved after the misprint: that episode is over; a later stop with
 // no new misprint is the old pause path (60 s + 4 min), not a halt.
 reset();moveAt=20000;assert(!cloudWait(3,3,60000)&&halts==0&&pauses==1&&tick==300200);
 // Jam / cover / paper with the misprint: wait as before for the operator;
 // the 30 s count starts only once that fault is gone (64 s), printer resumes at 70 s.
 for(unsigned f:{0x100u,0x4000u,0x40u}){reset();fault=f;moveAt=70000;
  assert(cloudWait(0,4,20000,true)&&halts==0&&pauses==0&&tick==70000&&has("printer_fault"));}
 // Same fault left in place forever would still wait; it clears, nothing moves: halt 30 s later.
 reset();fault=0x100;assert(!cloudWait(0,4,20000,true)&&halts==1&&pauses==0&&tick==94000);
 puts("PASS: production misprint halt (Máy 1 27/12): fail 30 s after a misprint stops the engine, cleanup without sheet_in_path wait, replay from confirmed sheet; cold/jam/cover/paper unchanged");
}
"""
with tempfile.TemporaryDirectory() as folder:
    cpp=Path(folder,'chain.cpp');cpp.write_text(chain_harness+chain_engine+chain_main)
    binary=str(Path(folder,'chain'))
    subprocess.run([compiler,*flags,str(cpp),'-o',binary],check=True)
    subprocess.run([binary],check=True)
