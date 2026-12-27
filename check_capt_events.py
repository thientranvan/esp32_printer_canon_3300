"""Production CAPT diagnostic ring and first-raster-failure latch."""
from pathlib import Path
import os,subprocess,tempfile
s=Path('station/capt_transport.h').read_text()
block=s[s.index('// RAM-only diagnostic ring'):s.index('static String captTransportJSON(')]+s[s.index('static portMUX_TYPE captTelemetryLock'):s.index('static void captObserve(')]
prefix=r'''
#include <atomic>
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <initializer_list>
#include <string>
#include "station/capt_status.h"
using std::min;
struct String:std::string{String(const char *s=""):std::string(s){}String(const std::string &s):std::string(s){}
 template<class T>String operator+(T v)const{return String(std::string(*this)+std::to_string(v));}
 String operator+(const char *v)const{return String(std::string(*this)+v);}String operator+(const String &v)const{return String(std::string(*this)+std::string(v));}
 String operator+(char v)const{return String(std::string(*this)+v);}unsigned length()const{return size();}};
static uint32_t tick=0;static uint32_t millis(){return tick;}
#define portMUX_TYPE int
#define portMUX_INITIALIZER_UNLOCKED 0
#define portENTER_CRITICAL(x) ((void)0)
#define portEXIT_CRITICAL(x) ((void)0)
struct {void printf(...){}} Serial;
static std::atomic<unsigned> captLastOpcode{0},captFailureOpcode{0},captFailureEndpoint{0},captFailureAt{0},captFailures{0};
static std::atomic<int> captLastError{0},captFirstError{0};
static std::atomic<unsigned> captFailureRequested{0},captFailureActual{0},captFirstOpcode{0},captFirstEndpoint{0};
'''
main=r'''
int main(){
 for(int i=0;i<5;++i){tick=100+i;captEvent('s',{1,1,0,0,0x84,0,0});}
 assert(captEventTotal==1&&captEvents[0].count==5&&captEvents[0].at==100);
 captLastOpcode=0xC0A0;captFailureRequested=4092;captFailureActual=0;tick=200;captTransferFailed(263,1);
 captLastOpcode=0xA0A8;captFailureRequested=64;tick=300;captTransferFailed(-1,0x82);captTransferFailed(-1,0x82);
 captLastOpcode=0xC0A0;captFailureRequested=4092;captFailureActual=512;tick=400;captTransferFailed(263,1);
 assert(captRasterAt==200&&captRasterError==263&&captRasterEndpoint==1&&captRasterRequested==4092&&captRasterActual==0);
 assert(captLastError==263&&captFailureActual==512&&captEventTotal==4&&captEvents[2].count==2);
 captRasterLatched=false;tick=500;captTransferFailed(263,1);assert(captRasterAt==500&&captRasterActual==512);
 captEvent('e',{39,18,0},"raster");
 String j=captEventsJSON(2);
 assert(j=="[[400,\"f\",2,49312,263,1,4092,512],[500,\"e\",1,\"raster\",39,18,0]]");
 for(int i=0;i<40;++i)captEvent('o',{i});
 assert(captEventTotal==45&&captEventsJSON(32).find("[500,\"o\",1,8]")==1&&captEventsJSON(99)==captEventsJSON(32));
 // Máy 1 frame stuck at 4/3/3/2 (03/12): STATUS0 0x8c14, bit 2 (buffer full) set.
 const char *hex="a8a03c00148c00000f000000000040000000040003000300020000005600000005000000550605000000000004000000020000000000000000000100";
 uint8_t frame[60];for(int i=0;i<60;++i)sscanf(hex+2*i,"%2hhx",&frame[i]);
 tick=600;captRecordFrame(frame,60);captRecordFrame(frame,60);
 assert(captEventsJSON(1)=="[[600,\"s\",2,4,3,3,2,0,0,0,35860]]"&&(35860&4));
 puts("PASS: CAPT event ring dedupes, wraps at 32, keeps the first C0A0 failure across later status failures, logs A0A8 STATUS0");
}
'''
with tempfile.TemporaryDirectory() as tmp:
 p=Path(tmp)/'test.cpp';p.write_text(prefix+block+main);exe=Path(tmp)/'test'
 subprocess.run(['c++','-std=c++11','-fsanitize=address,undefined','-I',str(Path.cwd()),str(p),'-o',str(exe)],check=True)
 subprocess.run([str(exe)],check=True,env=dict(os.environ,ASAN_OPTIONS='detect_leaks=0:halt_on_error=1'))
