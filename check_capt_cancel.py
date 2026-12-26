"""Compile production CAPT cancellation against a fake printer; no hardware needed."""
from pathlib import Path
import subprocess
import tempfile
source=Path('station/cloud_print.h').read_text()
engine=source[source.index('static bool cancelCapt('):source.index('// The LAN sender retains raster;')]
carry=source[source.index('static bool captCleanupCarry('):source.index('static std::atomic<bool> discardOrphanRequested')]
status=source[source.index('static void captStatusTask('):source.index('static void startCloud()')]
assert 'jobSnapshot().cleanupPending()){\n        cleanupAt=millis();if(captRetryCleanup(CaptStatusOwner)){captCleanupCarry(false);' in status
assert 'captCleanupRestore();startCaptTCP();' in Path('station/station.ino').read_text()
harness=r'''
#include "station/job_control.h"
#include "station/prepared_job.h"
#include "station/capt_status.h"
#include <atomic>
#include <cassert>
#include <vector>
#include <cstring>
#include <cstdio>
static bool cancelCapt(uint32_t owner,bool report=true);
static PrintControl::Job currentJob;
static int jobLock=0;
#define portENTER_CRITICAL(x) (void)(x)
#define portEXIT_CRITICAL(x) (void)(x)
#define pdMS_TO_TICKS(x) (x)
static std::atomic<unsigned> printerEpoch{1};
static PrintControl::Job jobSnapshot(){return currentJob;}
static bool claimCapt(unsigned owner){assert(owner==42);return true;}
static struct USB{bool connected=true,responsive=true,recovering=false;} usb;
static bool jobCommand(const char *id,const char *action){return currentJob.command(id,action);}
static void jobBegin(const char *id,const char *source,bool control){currentJob.begin(id,source,control);}
static void jobFinish(const char *state){currentJob.finish(state);}
static std::map<std::string,bool> nvs;static bool nvsFail=false;
struct Preferences{bool begin(const char *n,bool){assert(!strcmp(n,"print-capt"));return !nvsFail;}bool putBool(const char *k,bool v){nvs[k]=v;return true;}
 bool getBool(const char *k,bool d){return nvs.count(k)?nvs[k]:d;}bool isKey(const char *k){return nvs.count(k);}bool remove(const char *k){return nvs.erase(k);}void end(){}};
static USB readUSB(){return usb;}
static void jobPrinterSession(unsigned n){currentJob.printerSession=n;currentJob.sessionEpoch=printerEpoch;}
static void vTaskDelay(unsigned){}
static void cloudPut16(uint8_t *p,unsigned n){p[0]=n;p[1]=n>>8;}
static void cloudPut32(uint8_t *p,unsigned n){cloudPut16(p,n);cloudPut16(p+2,n>>16);}
static unsigned failOp=0,retained=0,started=0;static bool paper=false,staleSession=false,liveOld=false;
static std::vector<unsigned> ops;
static bool captExchange(uint8_t *out,size_t cap,unsigned owner,unsigned op,const uint8_t *p=nullptr,size_t n=0){
 assert(cap==80&&owner==42);ops.push_back(op);memset(out,0,cap);cloudPut16(out+2,op==0xA0A8?60:6);
 if(op==0xE0A6)assert(n==2&&p[0]==1&&p[1]==0);
 if(op==0xE0A5)assert(n==16&&Prepared::u32(p)==0xADEADBEE&&Prepared::u16(p+4)==0);
 if(op==0xA2A0){assert(n==8&&p[2]==30);cloudPut16(out+2,8);cloudPut16(out+6,9);}
 if(op==0xE1A1)assert(n==72&&p[16]==4&&Prepared::u16(p+18)==currentJob.printerSession);
 if(op==0xE0A9)assert(n==2&&Prepared::u16(p)==currentJob.printerSession);
 if(op==0xA0A8){cloudPut16(out+18,retained);cloudPut16(out+20,started);if(paper)cloudPut16(out+12,0x4000);}
 if(liveOld&&op==0xA2A0){cloudPut16(out+4,0x87);return false;}
 if(staleSession&&op==0xE0A6&&currentJob.printerSession==7){cloudPut16(out+4,0x87);return false;}
 return op!=failOp;
}
'''
main=r'''
static void begin(){currentJob.begin("job","cloud",true);currentJob.printerSession=7;currentJob.sessionEpoch=1;currentJob.completed=2;staleSession=false;ops.clear();}
int main(){
 begin();assert(cancelCapt(42));assert(!strcmp(currentJob.printerCancel,"cleared")&&currentJob.completed==2);
 assert((ops==std::vector<unsigned>{0xE0A6,0xE0A3,0xE0A2,0xE0A4,0xE0A5,0xE0A6,0xE1A1,0xE0A9,0xA0A8}));
 for(unsigned op:ops){begin();failOp=op;assert(!cancelCapt(42));assert(!strcmp(currentJob.printerCancel,"unverified"));assert(currentJob.completed==2&&currentJob.cancelOpcode==op);assert(std::find(ops.begin(),ops.end(),0xE0A9)!=ops.end());}
 failOp=0;begin();assert(currentJob.command("job","cancel"));assert(cancelCapt(42)&&currentJob.printerSession==7&&!strcmp(currentJob.printerCancel,"cleared"));
 assert(std::find(ops.begin(),ops.end(),0xA2A0)==ops.end());
 begin();staleSession=true;currentJob.command("job","cancel");assert(cancelCapt(42)&&currentJob.printerSession==9&&currentJob.cancelOpcode==0&&!strcmp(currentJob.printerCancel,"cleared"));
 assert(std::find(ops.begin(),ops.end(),0xA2A0)!=ops.end());
 begin();currentJob.command("job","cancel");printerEpoch=2;assert(cancelCapt(42)&&currentJob.sessionEpoch==2&&!strcmp(currentJob.printerCancel,"cleared"));printerEpoch=1;
 for(unsigned op:{0xA3A2u,0xA2A0u}){begin();staleSession=true;currentJob.command("job","cancel");failOp=op;assert(!cancelCapt(42)&&!strcmp(currentJob.printerCancel,"unverified"));assert(std::find(ops.begin(),ops.end(),0xE0A4)==ops.end());}
 failOp=0;retained=1;begin();assert(!cancelCapt(42)&&!strcmp(currentJob.printerCancel,"unverified"));
 retained=0;paper=true;begin();assert(!cancelCapt(42));paper=false;
 failOp=0;begin();printerEpoch=2;assert(!cancelCapt(42)&&ops.empty());printerEpoch=1;
 begin();usb.connected=false;assert(!cancelCapt(42)&&ops.empty());usb.connected=true;
 begin();currentJob.printerSession=0;assert(cancelCapt(42)&&ops.empty()&&!strcmp(currentJob.printerCancel,"not_started"));
 currentJob.finish("uncertain");assert(!cancelCapt(42)&&ops.empty()&&!strcmp(currentJob.printerCancel,"unverified"));
 puts("PASS: production Canon cancel/discard/release, empty-session reset, ACK failures, epoch/disconnect, no replay or progress inflation");
 // Máy 2 (26/12/2026): cancelled while the printer was off, request empty,
 // printer_cancel unverified. That held cloud claim and OTA until reboot.
 auto ended=[](const char *state){begin();currentJob.finish(state);strcpy(currentJob.printerCancel,"unverified");printerEpoch=2;ops.clear();};
 auto raster=[](){return std::find(ops.begin(),ops.end(),0xC0A0)!=ops.end();};
 ended("cancelled");assert(currentJob.cleanupPending()&&currentJob.needsCleanup());
 usb.connected=false;assert(!captRetryCleanup(42)&&ops.empty());usb.connected=true;
 usb.responsive=false;assert(!captRetryCleanup(42)&&ops.empty());usb.responsive=true;
 usb.recovering=true;assert(!captRetryCleanup(42)&&ops.empty());usb.recovering=false;
 started=1;assert(!captRetryCleanup(42)&&(ops==std::vector<unsigned>{0xA0A8})&&currentJob.cleanupPending());started=0;
 paper=true;ops.clear();assert(!captRetryCleanup(42)&&(ops==std::vector<unsigned>{0xA0A8}));paper=false;
 ops.clear();assert(captRetryCleanup(42));
 assert((ops==std::vector<unsigned>{0xA0A8,0xA3A2,0xA2A0,0xE0A6,0xE0A3,0xE0A2,0xE0A4,0xE0A5,0xE0A6,0xE1A1,0xE0A9,0xA0A8}));
 assert(!strcmp(currentJob.printerCancel,"cleared")&&currentJob.printerSession==9&&currentJob.sessionEpoch==2);
 assert(!currentJob.needsCleanup()&&!currentJob.cleanupPending()&&!strcmp(currentJob.state,"cancelled")&&currentJob.completed==2&&!raster());
 for(auto state:{"failed","resolved"}){ended(state);assert(captRetryCleanup(42)&&!currentJob.needsCleanup()&&!strcmp(currentJob.state,state));}
 // Old reservation still live on the same USB epoch: discard under the old ID.
 ended("cancelled");printerEpoch=1;liveOld=true;assert(captRetryCleanup(42)&&currentJob.printerSession==7&&!strcmp(currentJob.printerCancel,"cleared"));liveOld=false;
 // Stale epoch and no fresh reservation: never Discard with an old ID.
 ended("cancelled");liveOld=true;assert(!captRetryCleanup(42)&&!strcmp(currentJob.printerCancel,"unverified"));
 assert(std::find(ops.begin(),ops.end(),0xE0A4)==ops.end()&&currentJob.cleanupPending());liveOld=false;
 ended("cancelled");currentJob.printerSession=0;liveOld=true;assert(!captRetryCleanup(42)&&!strcmp(currentJob.printerCancel,"unverified")&&currentJob.cleanupPending());liveOld=false;
 for(unsigned op:{0xE0A4u,0xE0A9u}){ended("cancelled");failOp=op;assert(!captRetryCleanup(42)&&!strcmp(currentJob.printerCancel,"unverified")&&currentJob.cleanupPending()&&!raster());}
 failOp=0;assert(captRetryCleanup(42)&&!currentJob.needsCleanup());
 ended("cancelled");currentJob.deleteAfterStop=true;assert(captRetryCleanup(42)&&!currentJob.id[0]);
 // Not ended or still requested: other paths own them; this retry sends nothing.
 for(auto state:{"uncertain","waiting_printer","paused","completed"}){ended(state);assert(!captRetryCleanup(42)&&ops.empty());}
 ended("cancelled");strcpy(currentJob.request,"cancel_requested");assert(!captRetryCleanup(42)&&ops.empty());
 begin();strcpy(currentJob.printerCancel,"unverified");ops.clear();assert(!currentJob.cleanupPending()&&!captRetryCleanup(42)&&ops.empty());
 printerEpoch=1;
 // OTA carry: the duty survives a reboot and is cleared only after verification.
 currentJob=PrintControl::Job();assert(captCleanupCarry(false)&&nvs.empty());captCleanupRestore();assert(!currentJob.id[0]);
 assert(captCleanupCarry(true)&&nvs["cleanup"]);nvsFail=true;assert(!captCleanupCarry(true)&&captCleanupCarry(false));nvsFail=false;
 captCleanupRestore();assert(currentJob.cleanupPending()&&!strcmp(currentJob.printerCancel,"unverified")&&!currentJob.printerSession&&nvs["cleanup"]);
 assert(!PrintControl::Job().needsCleanup());
 ops.clear();assert(captRetryCleanup(42)&&!currentJob.needsCleanup()&&!raster());assert(captCleanupCarry(false)&&nvs.empty());
 puts("PASS: ended job with unverified cleanup retries Discard on idle printer only; no raster/replay, OTA reboot carries the duty");
}
'''
# Iterate a copy: each test replaces the captured command trace.
main=main.replace('for(unsigned op:ops){','auto expected=ops;for(unsigned op:expected){')
with tempfile.TemporaryDirectory() as folder:
 p=Path(folder)/'cancel.cpp';p.write_text(harness.replace('#include <vector>','#include <vector>\n#include <algorithm>\n#include <map>\n#include <string>')+engine+carry+main)
 out=Path(folder)/'cancel'
 subprocess.run(['/Library/Developer/CommandLineTools/usr/bin/clang++','-std=c++11','-isysroot','/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk','-I',str(Path.cwd()),str(p),'-o',str(out)],check=True)
 subprocess.run([str(out)],check=True)
