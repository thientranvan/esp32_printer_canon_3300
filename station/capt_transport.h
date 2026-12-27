#pragma once
#include "capt_status.h"
#include "capt_recovery.h"
#include <algorithm>
#include <initializer_list>

// ponytail: one diagnostic operation at a time, 4096 bytes; add job ownership
// and a spool before accepting concurrent print clients.
struct CaptCommand {
  std::atomic<int> state{0}; // 0 idle, 1 queued, 2 active, 3 result, 4 cancelling, 5 filling, 6 maintenance
  uint8_t data[4096];
  int size = 0;
  int received = 0;
  int error = 0;
  bool input = false;
  bool done = false; // USB client task only
  bool cancelled = false;
  uint32_t started = 0;
  usb_transfer_t *transfer = nullptr;
};
static CaptCommand captCommand;
static std::atomic<unsigned> captLastOpcode{0},captFailureOpcode{0},captFailureEndpoint{0},captFailureAt{0},captFailures{0};
static std::atomic<int> captLastError{0},captFirstError{0};
static std::atomic<unsigned> captFailureRequested{0},captFailureActual{0};
static std::atomic<unsigned> captFirstOpcode{0},captFirstEndpoint{0};
// RAM-only diagnostic ring: status changes, clear/discard opcodes, transfer
// failures, USB loss and engine stages. Consecutive duplicates only bump count.
// ponytail: 32 entries, duplicate check against the newest entry only; add
// persistence or per-kind slots if wedge loops still evict the trigger.
struct CaptEvent {uint32_t at,count;char kind;uint8_t n;int32_t v[8];const char *text;};
static CaptEvent captEvents[32];
static unsigned captEventTotal=0;
static portMUX_TYPE captEventLock=portMUX_INITIALIZER_UNLOCKED;
static void captEvent(char kind,std::initializer_list<int32_t> values={},const char *text=nullptr) {
  CaptEvent e={millis(),1,kind,uint8_t(min(values.size(),size_t(8))),{},text};
  std::copy(values.begin(),values.begin()+e.n,e.v);
  portENTER_CRITICAL(&captEventLock);
  auto *last=captEventTotal?&captEvents[(captEventTotal-1)%32]:nullptr;
  if(last&&last->kind==kind&&last->n==e.n&&last->text==text&&!memcmp(last->v,e.v,sizeof(e.v)))++last->count;
  else captEvents[captEventTotal++%32]=e;
  portEXIT_CRITICAL(&captEventLock);
}
static String captEventsJSON(unsigned limit) {
  portENTER_CRITICAL(&captEventLock);unsigned total=captEventTotal;portEXIT_CRITICAL(&captEventLock);
  String out="[";limit=min(limit,32u);
  for(unsigned i=total>limit?total-limit:0;i<total;++i){
    portENTER_CRITICAL(&captEventLock);auto e=captEvents[i%32];portEXIT_CRITICAL(&captEventLock);
    if(out.length()>1)out+=",";
    out+=String("[")+e.at+",\""+e.kind+"\","+e.count;if(e.text)out+=",\""+String(e.text)+"\"";
    for(unsigned k=0;k<e.n;++k)out+=String(",")+e.v[k];out+="]";
  }
  return out+"]";
}
// First C0A0 failure after the last accepted raster chunk; later status/cancel
// failures update last_* only, so the trigger survives cleanup.
static std::atomic<bool> captRasterLatched{false};
static std::atomic<int> captRasterError{0};
static std::atomic<unsigned> captRasterEndpoint{0},captRasterRequested{0},captRasterActual{0},captRasterAt{0};
static void captTransferFailed(int error,unsigned endpoint) {
  if(captLastOpcode.load()==0xC0A0&&!captRasterLatched.exchange(true)){
    captRasterError.store(error);captRasterEndpoint.store(endpoint);captRasterAt.store(millis());
    captRasterRequested.store(captFailureRequested.load());captRasterActual.store(captFailureActual.load());
  }
  captEvent('f',{int32_t(captLastOpcode.load()),error,int32_t(endpoint),int32_t(captFailureRequested.load()),int32_t(captFailureActual.load())});
  captLastError.store(error);captFailureOpcode.store(captLastOpcode.load());
  captFailureEndpoint.store(endpoint);captFailureAt.store(millis());
  if(captFailures.fetch_add(1)==0){captFirstError.store(error);captFirstOpcode.store(captLastOpcode.load());captFirstEndpoint.store(endpoint);}
  Serial.printf("CAPT transport error=%d opcode=%04x endpoint=%02x\n",error,captLastOpcode.load(),endpoint);
}
static String captTransportJSON(unsigned events=12) {
  String raster=captRasterAt.load()?String("{\"error\":")+captRasterError.load()+",\"endpoint\":"+captRasterEndpoint.load()+",\"requested_bytes\":"+captRasterRequested.load()+
    ",\"actual_bytes\":"+captRasterActual.load()+",\"at_ms\":"+captRasterAt.load()+"}":String("null");
  return String("{\"repair_state\":")+printerRepair.load()+",\"repair_error\":"+printerRepairError.load()+",\"state\":"+captCommand.state.load()+",\"failures\":"+captFailures.load()+
    ",\"repair_step\":"+printerRepairStep.load()+",\"repair_transfer_status\":"+printerRepairTransferStatus.load()+",\"first_error\":"+captFirstError.load()+",\"first_opcode\":"+captFirstOpcode.load()+",\"first_endpoint\":"+captFirstEndpoint.load()+
    ",\"last_error\":"+captLastError.load()+",\"requested_bytes\":"+captFailureRequested.load()+",\"actual_bytes\":"+captFailureActual.load()+",\"opcode\":"+captFailureOpcode.load()+
    ",\"endpoint\":"+captFailureEndpoint.load()+",\"error_age_ms\":"+
    (captFailures.load()?String(uint32_t(millis()-captFailureAt.load())):String("null"))+",\"raster_failure\":"+raster+",\"events\":"+captEventsJSON(events)+"}";
}
static portMUX_TYPE captTelemetryLock=portMUX_INITIALIZER_UNLOCKED;
static uint8_t captRawStatus[64]={};
static size_t captRawSize=0;
static uint32_t captRawAt=0, captServiceAt=0;
static unsigned captServiceCode=0,captServiceSub=0;
static CaptStatus::PaperSources captPaperSources;
static uint32_t captPaperAt=0;
static int captPaperSource=-1;
static void captSelectPaper(unsigned source) {
  portENTER_CRITICAL(&captTelemetryLock);captPaperSource=source<8?int(source):-1;portEXIT_CRITICAL(&captTelemetryLock);
}
static int captPaperPresent(unsigned source) {
  portENTER_CRITICAL(&captTelemetryLock);
  int present=captPaperAt&&uint32_t(millis()-captPaperAt)<10000?captPaperSources.present(source):-1;
  portEXIT_CRITICAL(&captTelemetryLock);return present;
}
static CaptStatus::Frames captFrames;
static void captRecordFrame(const uint8_t *p,size_t n) {
    unsigned op=CaptStatus::word(p);
    // STATUS0 (frame bytes 4-5) last: captdriver SPECS bit 2 "buffer full, do not
    // send data". Logged only; nothing gates on it until traces show it precedes NAK.
    if(op==0xA0A8&&n>=40){auto f=CaptStatus::decode(p);captEvent('s',{int32_t(f.decoded),int32_t(f.started),int32_t(f.exiting),int32_t(f.completed),p[12],p[13],p[16],int32_t(CaptStatus::word(p+4))});}
    portENTER_CRITICAL(&captTelemetryLock);
    if(op==0xA0A8 && n>=40){
      captRawSize=min(n,sizeof(captRawStatus));memcpy(captRawStatus,p,captRawSize);captRawAt=millis();
      if(!CaptStatus::decode(p).service){captServiceAt=0;captServiceCode=captServiceSub=0;}
    }else if(op==0xA2A2 && n>=12 && p[5] && p[5]<=16){
      captServiceCode=CaptStatus::word(p+8);captServiceSub=CaptStatus::word(p+10);captServiceAt=millis();
    }else if(op==0xA0A1 && CaptStatus::paperSources(p,n,captPaperSources)){
      captPaperAt=millis();
    }else if(op==0xE1A9 && n==6 && p[4]==0 && p[5]<8){
      captPaperSource=p[5];
    }
    portEXIT_CRITICAL(&captTelemetryLock);
}
static void captObserve(const uint8_t *data,size_t size) {
  captFrames.feed(data,size,[](const uint8_t *p,size_t n){captRecordFrame(p,n);});
}
static bool captFresh(uint32_t maxAge=10000) {
  portENTER_CRITICAL(&captTelemetryLock);bool fresh=captRawSize>=40 && uint32_t(millis()-captRawAt)<maxAge;portEXIT_CRITICAL(&captTelemetryLock);return fresh;
}
static bool captFault() {
  uint8_t data[64];size_t n;uint32_t at;
  portENTER_CRITICAL(&captTelemetryLock);n=captRawSize;at=captRawAt;memcpy(data,captRawStatus,n);portEXIT_CRITICAL(&captTelemetryLock);
  if(n<40||uint32_t(millis()-at)>10000)return false;
  auto f=CaptStatus::decode(data);
  portENTER_CRITICAL(&captTelemetryLock);int source=captPaperSource;portEXIT_CRITICAL(&captTelemetryLock);
  return f.service||f.jam||f.cover||f.paper||(source>=0&&captPaperPresent(source)==0);
}
static String captTelemetryJSON() {
  uint8_t data[64];size_t size;uint32_t at,serviceAt;unsigned code,sub;
  portENTER_CRITICAL(&captTelemetryLock);size=captRawSize;at=captRawAt;memcpy(data,captRawStatus,size);serviceAt=captServiceAt;code=captServiceCode;sub=captServiceSub;portEXIT_CRITICAL(&captTelemetryLock);
  String hex;const char *digits="0123456789abcdef";
  for(size_t i=0;i<size;++i){hex+=digits[data[i]>>4];hex+=digits[data[i]&15];}
  bool fresh=size>=40 && uint32_t(millis()-at)<10000 && readUSB().connected;
  CaptStatus::Flags f={};if(size>=40)f=CaptStatus::decode(data);
  portENTER_CRITICAL(&captTelemetryLock);int source=captPaperSource;uint32_t paperAt=captPaperAt;auto sources=captPaperSources;portEXIT_CRITICAL(&captTelemetryLock);
  bool paperFresh=fresh&&paperAt&&uint32_t(millis()-paperAt)<10000;
  if(paperFresh&&source>=0&&sources.present(source)==0)f.paper=true;
  String paper=",\"paper_sources\":{\"fresh\":"+String(paperFresh?"true":"false")+",\"selected\":"+(source>=0?String(source):String("null"))+",\"cassette1_present\":"+(paperFresh&&sources.present(1)>=0?String(sources.present(1)?"true":"false"):String("null"))+"}";
  char service[24]="";if(fresh&&f.service&&serviceAt&&uint32_t(millis()-serviceAt)<10000)snprintf(service,sizeof(service),"E%03X %04X",code,sub);
  String capabilities=",\"capabilities\":{\"service_code\":true,\"paper_required\":true,\"paper_jam\":true,\"cover_open\":true,\"toner_warning\":true,\"toner_percent\":false,\"all_faults_verified\":false},\"progress_unit\":\"impressions\",\"data_source\":\"capt\"";
  String decoded=String(",\"fresh\":")+(fresh?"true":"false")+",\"service_error\":"+(f.service?"true":"false")+
    ",\"service_code\":\""+service+"\",\"paper_jam\":"+(f.jam?"true":"false")+",\"cover_open\":"+(f.cover?"true":"false")+
    ",\"toner_warning\":"+(f.toner?"true":"false")+",\"paper_required\":"+(f.paper?"true":"false")+
    ",\"toner_percent\":null,\"decoded\":"+f.decoded+",\"started\":"+f.started+",\"exiting\":"+f.exiting+",\"completed\":"+f.completed;
  return "{\"opcode\":\"a0a8\",\"frame_hex\":\""+hex+"\",\"age_ms\":"+(at?String(uint32_t(millis()-at)):String("null"))+decoded+capabilities+paper+"}";
}

static portMUX_TYPE captOwnerLock = portMUX_INITIALIZER_UNLOCKED;
static constexpr uint32_t CaptCloudOwner=0xFFFFFFFE,CaptFirmwareOwner=0xFFFFFFFF;
static uint32_t captOwner = 0; // 1 = TCP session; >=2 = authenticated HTTP client
static uint32_t captOwnerAt = 0;

static bool captInUse() {
  portENTER_CRITICAL(&captOwnerLock); bool used=captOwner!=0; portEXIT_CRITICAL(&captOwnerLock); return used;
}

static bool claimCapt(uint32_t owner) {
  portENTER_CRITICAL(&captOwnerLock);
  int state = captCommand.state.load();
  if (captOwner >= 2 && captOwner != CaptCloudOwner && captOwner != CaptFirmwareOwner && uint32_t(millis() - captOwnerAt) >= 30000 && (state == 0 || state == 3))
    captOwner = 0;
  bool acquired = owner && (!captOwner || captOwner == owner);
  if (acquired) { captOwner = owner; captOwnerAt = millis(); }
  portEXIT_CRITICAL(&captOwnerLock);
  return acquired;
}

static void releaseCapt(uint32_t owner) {
  portENTER_CRITICAL(&captOwnerLock);
  if (captOwner == owner) captOwner = 0;
  portEXIT_CRITICAL(&captOwnerLock);
}

static bool captRequestUSBRepair(uint32_t owner) {
  if(printerRepair.load()==1||printerRepair.load()==2||!claimCapt(owner))return false;
  int state=captCommand.state.load();
  bool queued=(state==0||state==3)&&captCommand.state.compare_exchange_strong(state,6);
  if(queued){printerRepairError.store(0);printerRepairAwaitingStatus.store(false);printerRepair.store(1);}
  releaseCapt(owner);return queued;
}
// Only a post-reset, empty, fault-free CAPT frame advances the session generation.
// That lets existing sheet checkpoints restart without pretending ACK means ready.
static bool captVerifyUSBRepair(const uint8_t *frame,size_t size) {
  if(!printerRepairAwaitingStatus.load()||!frame||size<40||CaptStatus::word(frame)!=0xA0A8||
     CaptStatus::word(frame+2)<40||CaptStatus::word(frame+2)>size)return false;
  auto f=CaptStatus::decode(frame);
  if(f.service||f.jam||f.cover||f.paper||(CaptStatus::word(frame+12)&0x84))return false;
  for(unsigned i=0;i<4;++i)if(CaptStatus::word(frame+18+i*2))return false;
  if(!printerRepairAwaitingStatus.exchange(false))return false;
  printerEpoch.fetch_add(1);return true;
}

// One DMA-capable transfer for the serialized CAPT engine, reserved before network tasks fragment heap.
static usb_transfer_t *captTransferBuffer=nullptr;
static bool prepareCaptTransfer(){return captTransferBuffer||usb_host_transfer_alloc(4096,0,&captTransferBuffer)==ESP_OK;}
static void captTransferDone(usb_transfer_t *) { captCommand.done = true; }

static void serviceCapt(USBContext &context,USBStatus &status) {
  if(context.gone){
    captFrames.reset();portENTER_CRITICAL(&captTelemetryLock);
    captRawSize=0;captRawAt=captServiceAt=0;captServiceCode=captServiceSub=0;
    captPaperAt=0;captPaperSources={};captPaperSource=-1;
    portEXIT_CRITICAL(&captTelemetryLock);
  }
  auto &command = captCommand;
  int state = command.state.load();
  if (state == 1) {
    if (context.probe && !context.gone) {
      if (uint32_t(millis() - context.probeAt) >= 5000) {
        command.error = ESP_ERR_TIMEOUT;
        command.state.store(3);
      }
      return;
    }
    if (!context.device || context.gone || !context.claimed || context.probe) {
      command.error = ESP_ERR_INVALID_STATE;
      command.state.store(3);
      return;
    }
    if(!command.input&&command.size>=4){
      unsigned op=CaptStatus::word(command.data);captLastOpcode.store(op);
      if(op==0xE0A2||op==0xE0A3||op==0xE0A4)captEvent('o',{int32_t(op)});
    }
    command.done = false;
    command.cancelled = false;
    command.received = 0;
    if(command.size<1||command.size>4096||!prepareCaptTransfer()){command.error=ESP_ERR_NO_MEM;command.state.store(3);return;}
    command.transfer=captTransferBuffer;
    auto *transfer = command.transfer;
    transfer->device_handle = context.device;
    transfer->bEndpointAddress = command.input ? 0x82 : 0x01;
    transfer->num_bytes = command.size;
    transfer->actual_num_bytes = 0;
    transfer->callback = captTransferDone;
    if (!command.input) memcpy(transfer->data_buffer, command.data, command.size);
    command.error = usb_host_transfer_submit(transfer);
    if (command.error != ESP_OK) {
      captFailureRequested.store(command.size);captFailureActual.store(0);
      captTransferFailed(command.error,transfer->bEndpointAddress);
      command.transfer = nullptr;
      command.state.store(3);
      return;
    }
    command.started = millis();
    command.state.store(2);
    state = 2;
  }
  if ((state == 2 || state == 4) && command.done) {
    auto *transfer = command.transfer;
    if (!command.cancelled) {
      command.error = transfer->status == USB_TRANSFER_STATUS_COMPLETED ? ESP_OK : ESP_FAIL;
      if (command.error == ESP_OK) {
        if (command.input) {
          command.received = transfer->actual_num_bytes;
          memcpy(command.data, transfer->data_buffer, command.received);
          captObserve(command.data,command.received);
        } else if (transfer->actual_num_bytes != command.size) command.error = ESP_ERR_INVALID_SIZE;
      }
    }
    if(command.cancelled || command.error!=ESP_OK)captFrames.reset();
    if (!context.gone && (command.cancelled || command.error != ESP_OK)) {
      esp_err_t cleared = usb_host_endpoint_clear(context.device, transfer->bEndpointAddress);
      if (cleared != ESP_OK && command.error == ESP_OK) command.error = cleared;
    }
    if(command.error!=ESP_OK){
      captFailureRequested.store(command.size);captFailureActual.store(transfer->actual_num_bytes);
      captTransferFailed(command.error,transfer->bEndpointAddress);
    }else{
      // Successful bulk traffic proves USB liveness without interleaving
      // GET_DEVICE_ID with raster. CAPT freshness remains independently checked.
      if(!command.input&&captLastOpcode.load()==0xC0A0)captRasterLatched.store(false);
      status.responsive=true;status.responseAt=millis();status.heartbeatError=ESP_OK;publishUSB(status);
    }
    command.transfer = nullptr;
    command.state.store(3);
  } else if (state == 2 && uint32_t(millis() - command.started) >= CaptStatus::transferTimeout(command.input,captLastOpcode.load())) {
    command.cancelled = true;
    command.error = ESP_ERR_TIMEOUT;
    command.state.store(4);
    // timeout_ms is unsupported by this SDK. Halt/flush, then wait for callback;
    // never free an in-flight transfer, even if cancellation itself fails.
    esp_err_t error = usb_host_endpoint_halt(context.device, command.transfer->bEndpointAddress);
    if (error == ESP_OK) error = usb_host_endpoint_flush(context.device, command.transfer->bEndpointAddress);
    if (error != ESP_OK) command.error = error;
  }
}
