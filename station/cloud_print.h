#pragma once
#include <esp_http_client.h>
#include <esp_crt_bundle.h>
#include <cJSON.h>
#include <mbedtls/sha256.h>
#include <mbedtls/platform.h>
#include <esp_heap_caps.h>
#include <time.h>
#include "prepared_job.h"

// ponytail: one prepared job in PSRAM, <=7 MiB; VPS retains durable queue/files.
// No PDF renderer on ESP. Restart only after USB disconnect, from confirmed sheets.
static const char *cloudOrigin="https://quanly.lophocbinhminh.com";
static std::atomic<bool> cloudWorking{false}, cloudResolve{false}, cloudNeedsInspection{false};
static portMUX_TYPE cloudLock=portMUX_INITIALIZER_UNLOCKED;
struct CloudView { char state[24], error[128], job[65]; unsigned total, completed, submitted; int http, heartbeatHttp, claimHttp, eventHttp; bool progressKnown; char waitReason[32]; char heartbeatDiagnostic[192]; unsigned heartbeatDurationMs, heartbeatFailures; };
struct DownloadView {unsigned attempt=0,expected=0,received=0,duration=0;int http=0,error=0;char phase[32]="idle";};
static DownloadView downloadView;
static DownloadView downloadSnapshot(){portENTER_CRITICAL(&cloudLock);auto v=downloadView;portEXIT_CRITICAL(&cloudLock);return v;}
static void downloadProgress(const DownloadView &v){portENTER_CRITICAL(&cloudLock);downloadView=v;portEXIT_CRITICAL(&cloudLock);}
static String downloadJSON(){auto v=downloadSnapshot();return String("{\"attempt\":")+v.attempt+",\"expected\":"+v.expected+",\"received\":"+v.received+",\"duration_ms\":"+v.duration+",\"http\":"+v.http+",\"error\":"+v.error+",\"phase\":"+jsonString(v.phase)+"}";}
static CloudView cloudView={"disabled","","",0,0,0,0,0,0,0,false};
struct CloudEngineFailure {
  unsigned sequence=0,side=0,page=0,band=0,offset=0,expected=0,opcode=0,decoded=0,started=0,exiting=0,completed=0;
  int error=0,reply=-1;char stage[24]={},job[65]={};
};
static CloudEngineFailure cloudEngineFailure;
static String cloudEngineFailureJSON(){
  portENTER_CRITICAL(&cloudLock);auto v=cloudEngineFailure;portEXIT_CRITICAL(&cloudLock);
  return String("{\"sequence\":")+v.sequence+",\"job_id\":"+jsonString(v.job)+",\"stage\":"+jsonString(v.stage)+",\"side\":"+v.side+",\"source_page\":"+v.page+",\"band\":"+v.band+",\"offset\":"+v.offset+",\"expected_counter\":"+v.expected+",\"opcode\":"+v.opcode+",\"error\":"+v.error+",\"reply_code\":"+(v.reply>=0?String(v.reply):String("null"))+",\"decoded\":"+v.decoded+",\"started\":"+v.started+",\"exiting\":"+v.exiting+",\"completed\":"+v.completed+"}";
}
static bool cloudBusy() { return cloudWorking.load(); }
static CloudView cloudSnapshot() { portENTER_CRITICAL(&cloudLock); auto v=cloudView; portEXIT_CRITICAL(&cloudLock); return v; }
static void cloudState(const char *state,const char *error="",const char *waitReason="") {
  if(ippBusy.load())return;
  portENTER_CRITICAL(&cloudLock); strlcpy(cloudView.state,state,sizeof(cloudView.state)); strlcpy(cloudView.error,error,sizeof(cloudView.error)); strlcpy(cloudView.waitReason,waitReason,sizeof(cloudView.waitReason)); portEXIT_CRITICAL(&cloudLock);
}
static String cloudStatusJSON() {
  auto v=cloudSnapshot();
  return String("{\"download\":")+downloadJSON()+",\"enabled\":"+(stationSettings.cloudEnabled?"true":"false")+",\"state\":"+jsonString(v.state)+
    ",\"engine_failure\":"+cloudEngineFailureJSON()+",\"error\":"+jsonString(v.error)+",\"wait_reason\":"+jsonString(v.waitReason)+",\"http\":"+v.http+",\"heartbeat_http\":"+v.heartbeatHttp+",\"claim_http\":"+v.claimHttp+",\"event_http\":"+v.eventHttp+",\"heartbeat_diagnostic\":"+jsonString(v.heartbeatDiagnostic)+",\"heartbeat_duration_ms\":"+v.heartbeatDurationMs+",\"heartbeat_failures\":"+v.heartbeatFailures+",\"job\":"+jsonString(v.job)+
    ",\"progress_known\":"+(v.progressKnown?"true":"false")+",\"total\":"+v.total+",\"submitted\":"+v.submitted+",\"completed\":"+v.completed+"}";
}
static String cloudText(cJSON *object,const char *key) {
  auto *v=cJSON_GetObjectItemCaseSensitive(object,key); return cJSON_IsString(v)?String(v->valuestring):String("");
}
static bool cloudIdentifier(const String &s,size_t minimum=1,size_t maximum=64) {
  if(s.length()<minimum || s.length()>maximum) return false;
  for(char c:s) if(!isalnum(uint8_t(c)) && c!='-' && c!='_') return false;
  return true;
}
#include "server_queue.h"
static String cloudPath(const String &suffix) { return "/api/print/v1/stations/"+stationID+suffix; }
static esp_http_client_handle_t cloudClient(const String &path,const String &lease="",bool asynchronous=false) {
  String url=String(cloudOrigin)+cloudPath(path);
  esp_http_client_config_t cfg={}; cfg.url=url.c_str(); cfg.crt_bundle_attach=esp_crt_bundle_attach;
  cfg.keep_alive_enable=true; cfg.is_async=asynchronous; cfg.timeout_ms=10000; cfg.disable_auto_redirect=true; cfg.buffer_size=2048;
  auto h=esp_http_client_init(&cfg);
  if(h) {
    String auth="Bearer "+String(stationSettings.cloudToken);
    esp_http_client_set_header(h,"Authorization",auth.c_str());
    esp_http_client_set_header(h,"Accept-Encoding","identity");
    if(lease.length())esp_http_client_set_header(h,"X-Print-Lease",lease.c_str());
  }
  return h;
}
// Native synchronous perform owns TLS partial writes and response framing.
// Each handle belongs to one task. No automatic application-level POST replay.
struct CloudResponse { String *body; const char *phase="open"; bool overflow=false; };
static esp_err_t cloudResponseEvent(esp_http_client_event_t *event) {
  auto *r=static_cast<CloudResponse *>(event->user_data);if(!r)return ESP_OK;
  switch(event->event_id){
    case HTTP_EVENT_ON_CONNECTED:r->phase="connected";break;
    case HTTP_EVENT_HEADERS_SENT:r->phase="headers_sent";break;
    case HTTP_EVENT_ON_HEADER:r->phase="response_headers";break;
    case HTTP_EVENT_ON_DATA:
      r->phase="read";
      if(event->data_len<0||size_t(event->data_len)>8192-r->body->length()||
         !r->body->concat(static_cast<const char *>(event->data),event->data_len)){
        r->overflow=true;return ESP_FAIL;
      }
      break;
    case HTTP_EVENT_ON_FINISH:r->phase="finish";break;
    default:break;
  }
  return ESP_OK;
}
static int cloudPost(const String &path,const String &body,String &response,const String &lease="",esp_http_client_handle_t reusable=nullptr,String *diagnostic=nullptr) {
  response="";int status=-1;uint32_t started=millis();String detail;
  auto h=reusable?reusable:cloudClient(path,lease);CloudResponse result;result.body=&response;
  int performed=ESP_FAIL,setup=ESP_FAIL;unsigned resumes=0;
  if(h){
    setup=esp_http_client_set_method(h,HTTP_METHOD_POST);
    if(setup==ESP_OK)setup=esp_http_client_set_header(h,"Content-Type","application/json");
    if(setup==ESP_OK)setup=esp_http_client_set_event_handler(h,cloudResponseEvent);
    if(setup==ESP_OK)setup=esp_http_client_set_user_data(h,&result);
    if(setup==ESP_OK)setup=esp_http_client_set_post_field(h,body.c_str(),body.length());
    if(setup==ESP_OK){
      while(true){
        performed=esp_http_client_perform(h);
        // IDF 5.5.5 retains REQ_COMPLETE_DATA when fetch_headers returns EAGAIN.
        // Resume that request; do not reset its POST field or restart its headers.
        uint32_t elapsed=millis()-started;
        if(performed!=ESP_ERR_HTTP_EAGAIN||result.overflow||elapsed>=10000)break;
        ++resumes;esp_http_client_set_timeout_ms(h,min(uint32_t(5000),10000-elapsed));
        vTaskDelay(pdMS_TO_TICKS(10));
      }
      if(performed==ESP_OK&&!result.overflow&&esp_http_client_is_complete_data_received(h))
        status=esp_http_client_get_status_code(h);
    }
  }
  if(status<0){
    int tls=0,flags=0;if(h)esp_http_client_get_and_clear_last_tls_error(h,&tls,&flags);
    char text[176];snprintf(text,sizeof(text),"phase=%s setup=%d perform=%d tls=%d flags=%x errno=%d resumes=%u ms=%u bytes=%u overflow=%d heap=%u",result.phase,setup,performed,tls,unsigned(flags),h?esp_http_client_get_errno(h):0,resumes,unsigned(millis()-started),(unsigned)response.length(),int(result.overflow),(unsigned)ESP.getFreeHeap());detail=text;response="";
  }
  if(h){
    // Stack context and POST body must not survive this call on a reused handle.
    esp_http_client_set_event_handler(h,nullptr);esp_http_client_set_user_data(h,nullptr);
    esp_http_client_set_post_field(h,nullptr,0);
    if(!reusable){esp_http_client_close(h);esp_http_client_cleanup(h);}
    else {esp_http_client_set_timeout_ms(h,5000);if(status<0)esp_http_client_close(h);}
  }
  if(diagnostic)*diagnostic=detail;
  uint32_t duration=millis()-started;
  portENTER_CRITICAL(&cloudLock);
  if(path=="/heartbeat"){
    cloudView.heartbeatHttp=status;cloudView.heartbeatDurationMs=duration;
    if(status==200||status==204)cloudView.heartbeatFailures=0;
    else {++cloudView.heartbeatFailures;snprintf(cloudView.heartbeatDiagnostic,sizeof(cloudView.heartbeatDiagnostic),"HTTP=%d %.174s",status,detail.c_str());}
  }
  else if(path!="/clients/enroll"){cloudView.http=status;if(path=="/jobs/claim")cloudView.claimHttp=status;else cloudView.eventHttp=status;}
  portEXIT_CRITICAL(&cloudLock);
  return status;
}
// Claim polls otherwise create a fresh TLS handshake every ~0.5s while idle.
// One claim handle, owned only by cloudTask; release it before downloading a job.
static esp_http_client_handle_t cloudClaimClient=nullptr;
static int cloudClaim(String &response,String &diagnostic){
  if(!cloudClaimClient)cloudClaimClient=cloudClient("/jobs/claim");
  int code=cloudPost("/jobs/claim","{\"schema\":1,\"max_bytes\":7340032,\"format\":\"espjob-v1\"}",response,"",cloudClaimClient,&diagnostic);
  if(code!=204&&cloudClaimClient){esp_http_client_cleanup(cloudClaimClient);cloudClaimClient=nullptr;}
  return code;
}
static String cloudBoot;
static std::atomic<bool> cloudOnline{false};
static std::atomic<uint32_t> cloudCommandSeq{0};
static std::atomic<int> cloudCommandResult{0};
static bool cloudHeartbeat(bool force=false) {return cloudOnline.load();}
static String jobStatusJSON(const PrintControl::Job &j) {
  return String("{\"recovery\":{\"automatic\":")+(j.automaticRecovery?"true":"false")+",\"confirmed_sheets\":"+(j.automaticRecovery?String(j.completedSheets):String("null"))+",\"next_sheet\":"+(j.automaticRecovery&&strcmp(j.state,"completed")?String(j.completedSheets+1):String("null"))+"},\"title\":"+jsonString(j.title)+",\"client_name\":"+jsonString(j.client)+",\"client_os\":"+jsonString(j.os)+",\"progress_known\":"+(j.total?"true":"false")+",\"progress_unit\":\"impressions\",\"actions\":{\"pause\":"+(j.canPause()?"true":"false")+",\"resume\":"+(j.canResume()?"true":"false")+",\"cancel\":"+(j.canCancel()?"true":"false")+",\"delete\":"+(j.canDelete()?"true":"false")+"},\"id\":"+jsonString(j.id)+",\"source\":"+jsonString(j.source)+",\"state\":"+jsonString(j.state)+
    ",\"request\":"+jsonString(j.request)+",\"printer_cancel\":"+jsonString(j.printerCancel)+",\"cancel_failed_opcode\":"+j.cancelOpcode+",\"cancel_reply\":"+j.cancelReply+",\"printer_session\":"+j.printerSession+",\"session_epoch\":"+j.sessionEpoch+",\"printer_epoch\":"+printerEpoch.load()+",\"active\":"+(j.active?"true":"false")+",\"controllable\":"+(j.controllable?"true":"false")+
    ",\"total\":"+j.total+",\"completed\":"+j.completed+"}";
}
static String jobStatusJSON() {return jobStatusJSON(jobSnapshot());}
static String cloudHeartbeatBody() {
  auto u=readUSB();auto j=jobSnapshot();bool lanJob=j.id[0] && !strcmp(j.source,"lan");
  String printer=u.recovering?"recovering":(u.error||captFault())?"error":!u.connected?"disconnected":(!u.responsive||!captFresh())?"unresponsive":(lanJob&&j.active)?"busy_lan":cloudWorking.load()?"busy_cloud":"idle";
  String body="{\"schema\":1,\"wifi_diagnostics\":"+wifiDiagnosticsJSON()+",\"firmware\":"+firmwareJSON()+",\"status_source\":\"esp32\",\"boot_id\":"+jsonString(cloudBoot)+",\"name\":"+jsonString(stationName)+
    ",\"ip\":"+jsonString(WiFi.localIP().toString())+",\"uptime_s\":"+millis()/1000+
    ",\"printer\":{\"state\":"+jsonString(printer)+",\"ready_verified\":false,\"usb_connected\":"+(u.connected?"true":"false")+
    ",\"usb_responsive\":"+(u.responsive?"true":"false")+",\"error_code\":"+u.error+",\"capt_transport\":"+captTransportJSON()+",\"capt\":"+captTelemetryJSON()+"},\"lan\":{\"active\":"+(lanJob&&j.active?"true":"false")+
    ",\"total\":"+String(lanJob?j.total:0)+",\"completed\":"+String(lanJob?j.completed:0)+"},\"cloud\":"+cloudStatusJSON()+",\"job\":"+jobStatusJSON(j)+",\"queue_command\":"+queueCommandJSON()+"}";
  return body;
}
// Dedicated network task: HTTPS cannot block USB engine/status or local controls.
static void cloudTelemetryTask(void *) {
  String previous;uint32_t sent=0,sequence=0;auto h=cloudClient("/heartbeat");
  // Server capture showed valid requests aborted during ~1.45s upstream waits.
  // This independent task can wait without blocking USB or local controls.
  if(h)esp_http_client_set_timeout_ms(h,5000);
  while(true) {
    if(stationSettings.cloudEnabled && WiFi.isConnected() && time(nullptr)>1700000000) {
      String body=cloudHeartbeatBody();
      auto *j=cJSON_Parse(body.c_str());
      if(j){cJSON_DeleteItemFromObject(cJSON_GetObjectItem(j,"firmware"),"memory");cJSON_DeleteItemFromObject(j,"uptime_s");auto *printer=cJSON_GetObjectItem(j,"printer");auto *capt=cJSON_GetObjectItem(printer,"capt");
        cJSON_DeleteItemFromObject(capt,"age_ms");cJSON_DeleteItemFromObject(cJSON_GetObjectItem(printer,"capt_transport"),"events");auto *cloud=cJSON_GetObjectItem(j,"cloud");cJSON_DeleteItemFromObject(cloud,"http");cJSON_DeleteItemFromObject(cloud,"heartbeat_duration_ms");}
      char *encoded=j?cJSON_PrintUnformatted(j):nullptr;String key=encoded?String(encoded):String("");free(encoded);cJSON_Delete(j);
      if(key!=previous || uint32_t(millis()-sent)>=1000) {
        body.remove(body.length()-1);body+=",\"telemetry_seq\":"+String(++sequence)+",\"command_ack\":{\"seq\":"+String(cloudCommandSeq.load())+",\"result\":"+jsonString(cloudCommandResult.load()==1?"accepted":cloudCommandResult.load()==2?"rejected":"none")+"}}";
        if(!h){h=cloudClient("/heartbeat");if(h)esp_http_client_set_timeout_ms(h,5000);}
        sent=millis();String response;int code=cloudPost("/heartbeat",body,response,"",h);cloudOnline.store(code==200||code==204);
        // A failed TLS stream must not retain parser/transport state across snapshots.
        if(code<0&&h){esp_http_client_cleanup(h);h=nullptr;}
        if(code==200){auto *r=cJSON_Parse(response.c_str());updateServerQueue(r);auto *cmd=cJSON_GetObjectItemCaseSensitive(r,"command");
          String target=cloudText(cmd,"job_id"),action=cloudText(cmd,"action");
          auto *n=cJSON_GetObjectItemCaseSensitive(cmd,"seq");double seq=cJSON_IsNumber(n)?n->valuedouble:0;
          if(cloudText(cmd,"boot_id")==cloudBoot && seq>=1 && seq<=2147483647 && seq==uint32_t(seq) && uint32_t(seq)>cloudCommandSeq.load()){
            bool ok=cloudIdentifier(target)&&jobCommand(target,action);cloudCommandResult.store(ok?1:2);cloudCommandSeq.store(uint32_t(seq));
          }cJSON_Delete(r);}
        if(code==200||code==204)previous=key;
      }
    }else cloudOnline.store(false);
    vTaskDelay(pdMS_TO_TICKS(250));
  }
}
struct DownloadBuffer {uint8_t *data;size_t size,received=0;bool overflow=false;uint32_t started;DownloadView view;};
static esp_err_t cloudDownloadEvent(esp_http_client_event_t *event){
 auto *b=static_cast<DownloadBuffer*>(event->user_data);if(!b)return ESP_OK;
 if(event->event_id==HTTP_EVENT_ON_DATA){
  if(esp_http_client_get_status_code(event->client)!=200)return ESP_OK;
  if(event->data_len<0||size_t(event->data_len)>b->size-b->received){b->overflow=true;return ESP_FAIL;}
  memcpy(b->data+b->received,event->data,event->data_len);b->received+=event->data_len;
  b->view.received=b->received;strcpy(b->view.phase,"receiving");
 }else if(event->event_id==HTTP_EVENT_HEADERS_SENT)strcpy(b->view.phase,"headers_sent");
 b->view.duration=millis()-b->started;downloadProgress(b->view);return ESP_OK;
}
static bool cloudDownload(const String &id,const String &lease,uint8_t *data,size_t size,const String &expected){
 uint32_t began=millis();DownloadView view;view.expected=size;
 // GET retries are safe only here, before USB submission. Never replay a print transfer.
 for(unsigned attempt=1;attempt<=3&&uint32_t(millis()-began)<240000;++attempt){
  view.attempt=attempt;view.received=0;view.http=0;view.error=0;strcpy(view.phase,"open");downloadProgress(view);
  auto h=cloudClient("/jobs/"+id+"/data",lease,true);
  if(!h){view.error=ESP_ERR_NO_MEM;strcpy(view.phase,"http_allocation");downloadProgress(view);return false;}
  DownloadBuffer buffer{data,size,0,false,began,view};
  int result=esp_http_client_set_method(h,HTTP_METHOD_GET);
  if(result==ESP_OK)result=esp_http_client_set_event_handler(h,cloudDownloadEvent);
  if(result==ESP_OK)result=esp_http_client_set_user_data(h,&buffer);
  if(result==ESP_OK){
   do{
    unsigned elapsed=millis()-began;if(elapsed>=240000){result=ESP_ERR_TIMEOUT;break;}
    esp_http_client_set_timeout_ms(h,min(15000U,240000-elapsed));result=esp_http_client_perform(h);
    if(result==ESP_ERR_HTTP_EAGAIN)vTaskDelay(pdMS_TO_TICKS(10));
   }while(result==ESP_ERR_HTTP_EAGAIN&&!buffer.overflow);
  }
  view=buffer.view;view.received=buffer.received;view.duration=millis()-began;view.error=result;view.http=esp_http_client_get_status_code(h);
  bool complete=result==ESP_OK&&!buffer.overflow&&view.http==200&&buffer.received==size&&esp_http_client_is_complete_data_received(h);
  bool lengthOK=esp_http_client_is_chunked_response(h)||esp_http_client_get_content_length(h)==int64_t(size);
  esp_http_client_close(h);esp_http_client_cleanup(h);
  if(complete&&lengthOK){
   uint8_t hash[32];char text[65]={};
   if(mbedtls_sha256(data,size,hash,0)!=0){strcpy(view.phase,"hash_error");downloadProgress(view);return false;}
   for(unsigned i=0;i<32;++i)snprintf(text+i*2,3,"%02x",hash[i]);
   bool valid=expected==text;strcpy(view.phase,valid?"verified":"checksum_mismatch");downloadProgress(view);return valid;
  }
  strcpy(view.phase,buffer.overflow?"body_overflow":view.http==200&&!lengthOK?"length_mismatch":view.http==200?"incomplete_body":"http_error");downloadProgress(view);
  if(buffer.overflow||(view.http>=400&&view.http<500&&view.http!=408&&view.http!=429)||(view.http==200&&!lengthOK))return false;
  vTaskDelay(pdMS_TO_TICKS(250));
 }
 return false;
}
// Cloud uses a reserved owner, renewed for every transfer; shares USB arbiter with LAN.
static constexpr uint32_t CloudOwner=CaptCloudOwner;
static bool cloudTransfer(uint8_t *data,int size,bool input,int &received,uint32_t owner=CloudOwner) {
  if(!claimCapt(owner) || readUSB().recovering)return false;
  int state=captCommand.state.load();
  if((state!=0 && state!=3)||!captCommand.state.compare_exchange_strong(state,5))return false;
  captCommand.size=size;captCommand.input=input;captCommand.received=0;captCommand.error=0;
  if(!input)memcpy(captCommand.data,data,size);captCommand.state.store(1);
  uint32_t start=millis();unsigned limit=CaptStatus::transferTimeout(input,input?0:CaptStatus::word(data))+3000;
  while(captCommand.state.load()!=3) { if(uint32_t(millis()-start)>limit)return false;vTaskDelay(pdMS_TO_TICKS(2)); }
  if(captCommand.error!=ESP_OK)return false;
  received=captCommand.received;if(input)memcpy(data,captCommand.data,received);return true;
}
static uint8_t cloudBuffer[4096];
static void cloudPut16(uint8_t *p,unsigned n){p[0]=n;p[1]=n>>8;}
static void cloudPut32(uint8_t *p,uint32_t n){cloudPut16(p,n);cloudPut16(p+2,n>>16);}
static bool captExchange(uint8_t *buffer,size_t capacity,uint32_t owner,unsigned op,const uint8_t *payload=nullptr,size_t size=0,bool reply=true) {
  if(size+4>capacity)return false;
  cloudPut16(buffer,op);cloudPut16(buffer+2,size+4);
  if(size)memcpy(buffer+4,payload,size);
  int n=0;if(!cloudTransfer(buffer,size+4,false,n,owner))return false;
  if(!reply)return true;
  if(!CaptStatus::reply(buffer,capacity,op,[owner](uint8_t *p,int size,int &n){return cloudTransfer(p,size,true,n,owner);}))return false;
  captRecordFrame(buffer,Prepared::u16(buffer+2));
  if(Prepared::u16(buffer+2)<6 || (buffer[4]&128))return false;
  return true;
}
static bool cloudCommand(unsigned op,const uint8_t *payload=nullptr,size_t size=0,bool reply=true) {
  return captExchange(cloudBuffer,sizeof(cloudBuffer),CloudOwner,op,payload,size,reply);
}
static bool cloudPrintFailed(const char *stage,unsigned side,unsigned page,unsigned band=0,unsigned offset=0,unsigned expected=0){
  CloudEngineFailure v;v.side=side;v.page=page;v.band=band;v.offset=offset;v.expected=expected;
  v.opcode=captLastOpcode.load();v.error=captCommand.error;strlcpy(v.stage,stage,sizeof(v.stage));
  auto j=jobSnapshot();strlcpy(v.job,j.id,sizeof(v.job));
  if(captCommand.input&&Prepared::u16(cloudBuffer)==v.opcode&&Prepared::u16(cloudBuffer+2)>=6)v.reply=Prepared::u16(cloudBuffer+4);
  portENTER_CRITICAL(&captTelemetryLock);
  if(captRawSize>=40){auto f=CaptStatus::decode(captRawStatus);v.decoded=f.decoded;v.started=f.started;v.exiting=f.exiting;v.completed=f.completed;}
  portEXIT_CRITICAL(&captTelemetryLock);
  portENTER_CRITICAL(&cloudLock);v.sequence=cloudEngineFailure.sequence+1;cloudEngineFailure=v;portEXIT_CRITICAL(&cloudLock);
  captEvent('e',{int32_t(side),int32_t(band),int32_t(offset)},stage);
  Serial.printf("CAPT engine failure stage=%s side=%u page=%u band=%u offset=%u expected=%u opcode=%04x error=%d reply=%d counters=%u/%u/%u/%u\n",v.stage,v.side,v.page,v.band,v.offset,v.expected,v.opcode,v.error,v.reply,v.decoded,v.started,v.exiting,v.completed);
  return false;
}
// Canon LBP3300: GoOffline(1), ClearMisprint, ClearError, DiscardData,
// cancelled job info (stage 4), release reservation. No engine/USB power reset.
static bool cancelCapt(uint32_t owner,bool report) {
  auto j=jobSnapshot();uint8_t buffer[80],offline[2]={1,0},id[2];
  bool ok=!j.printerSession&&!j.unresolved();
  bool acquired=false;
  if(j.printerSession&&(j.sessionEpoch==printerEpoch.load()||(report&&j.stopping()))&&readUSB().connected){
    for(unsigned i=0;i<20&&!(acquired=claimCapt(owner));++i)vTaskDelay(pdMS_TO_TICKS(50));
  }
  if(acquired){
    portENTER_CRITICAL(&jobLock);if(currentJob.matches(j.id))currentJob.cancelOpcode=currentJob.cancelReply=0;portEXIT_CRITICAL(&jobLock);
    auto command=[&](unsigned op,const uint8_t *p=nullptr,size_t n=0){
      bool result=captExchange(buffer,sizeof(buffer),owner,op,p,n);
      if(!result){portENTER_CRITICAL(&jobLock);if(currentJob.matches(j.id)&&!currentJob.cancelOpcode){currentJob.cancelOpcode=op;currentJob.cancelReply=Prepared::u16(buffer+4);}portEXIT_CRITICAL(&jobLock);}
      return result;
    };
    auto cleanup=[&](){
    bool cleared=command(0xE0A6,offline,2)&&command(0xE0A3)&&command(0xE0A2)&&command(0xE0A4);
    // Discard leaves historical counters. Canon GoOnline(page 0) starts an empty
    // buffer; stop it again so existing LAN clients also see a clean baseline.
    uint8_t online[16]={};cloudPut32(online,0xADEADBEE);
    if(cleared)cleared=command(0xE0A5,online,sizeof(online))&&command(0xE0A6,offline,2);
    uint8_t info[72]={};info[16]=4;info[17]=1;cloudPut16(info+18,j.printerSession);cloudPut16(info+20,65116);cloudPut16(info+22,65116);
    cloudPut16(id,j.printerSession);
    // Release even when an earlier cleanup command fails; never report cleared then.
    bool ended=command(0xE1A1,info,sizeof(info));bool released=command(0xE0A9,id,2);
    bool idle=command(0xA0A8)&&Prepared::u16(buffer+2)>=40&&!(Prepared::u16(buffer+12)&0x84);
    if(idle){auto f=CaptStatus::decode(buffer);idle=!f.service&&!f.jam&&!f.cover&&!f.paper;
      for(unsigned i=0;i<4;++i)idle=idle&&!Prepared::u16(buffer+18+i*2);}
    return cleared&&ended&&released&&idle;
    };
    // A live reservation rejects a second reservation (CAPT 0x87). Use it first.
    if(j.sessionEpoch==printerEpoch.load())ok=cleanup();
    if(!ok&&report&&j.stopping()){
      uint8_t reservation[8]={0,0,30};
      if(command(0xA3A2)&&command(0xA2A0,reservation,8)&&Prepared::u16(buffer+2)==8){
        j.printerSession=Prepared::u16(buffer+6);jobPrinterSession(j.printerSession);ok=cleanup();
      }
    }
    if(ok){portENTER_CRITICAL(&jobLock);if(currentJob.matches(j.id))currentJob.cancelOpcode=currentJob.cancelReply=0;portEXIT_CRITICAL(&jobLock);}

  }
  portENTER_CRITICAL(&jobLock);
  if(report&&currentJob.matches(j.id))strcpy(currentJob.printerCancel,ok?(j.printerSession?"cleared":"not_started"):"unverified");
  portEXIT_CRITICAL(&jobLock);return ok;
}
// An ended job with an unverified CAPT session holds claims, IPP and LAN until
// a verified Discard. Retry on a fault-free engine with no sheet in the path.
static bool captRetryCleanup(uint32_t owner) {
  auto j=jobSnapshot();auto u=readUSB();uint8_t b[80];
  if(!j.cleanupPending()||!u.connected||!u.responsive||u.recovering)return false;
  auto command=[&](unsigned op,const uint8_t *p=nullptr,size_t n=0){return captExchange(b,sizeof(b),owner,op,p,n);};
  if(!command(0xA0A8)||Prepared::u16(b+2)<40)return false;
  auto f=CaptStatus::decode(b);if(f.service||f.jam||f.cover||f.paper||f.started!=f.completed)return false;
  // A live old reservation rejects this one (0x87); cancelCapt then uses the old ID.
  uint8_t reservation[8]={0,0,30};
  if(command(0xA3A2)&&command(0xA2A0,reservation,8)&&Prepared::u16(b+2)==8)jobPrinterSession(Prepared::u16(b+6));
  bool ok=jobSnapshot().printerSession&&cancelCapt(owner);
  if(ok&&j.deleteAfterStop)jobCommand(j.id,"delete");
  return ok;
}
// The LAN sender retains raster; recover its disconnected session only from confirmed whole sheets.
static bool lanResetInterruptedSession(uint32_t owner,PrintRecovery::Checkpoint &checkpoint){
 auto j=jobSnapshot();auto usb=readUSB();
 if(j.active||!j.waiting()||strcmp(j.source,"lan")||!j.matches(checkpoint.id.c_str())||j.stopping()||
    !j.printerSession||j.sessionEpoch!=printerEpoch.load()||checkpoint.epoch!=printerEpoch.load()||
    !usb.connected||!usb.responsive||usb.recovering)return false;
 uint8_t buffer[134];auto command=[&](unsigned op,const uint8_t *p=nullptr,size_t n=0){return captExchange(buffer,sizeof(buffer),owner,op,p,n);};
 if(!command(0xA0A1)||captPaperPresent(1)!=1||!command(0xA0A8)||Prepared::u16(buffer+2)<40)return false;
 auto f=CaptStatus::decode(buffer);if(f.service||f.jam||f.cover||f.paper)return false;
 if(!checkpoint.observe(f.completed))return false;
 jobProgress(j.total,checkpoint.confirmed);jobRecoveryProgress(checkpoint);
 uint8_t reservation[8]={0,0,30};
 if(!command(0xA3A2)||!command(0xA2A0,reservation,8)||Prepared::u16(buffer+2)!=8)return false;
 jobPrinterSession(Prepared::u16(buffer+6));
 if(!cancelCapt(owner,false)||!command(0xA0A8)||Prepared::u16(buffer+2)<40)return false;
 f=CaptStatus::decode(buffer);if(f.service||f.jam||f.cover||f.paper||(Prepared::u16(buffer+12)&0x84))return false;
 for(unsigned i=0;i<4;++i)if(Prepared::u16(buffer+18+i*2))return false;
 return true;
}
static PrintRecovery::Checkpoint cloudRecovery;
static bool cloudTracking=false,cloudPreflight=false,cloudCompletingDuplex=false;static uint32_t cloudFaultTime=0;
// Misprint stall (Máy 1 27/12 job_ab49ca99): misprint seen since the counters
// last moved, engine stopped (no 0x84), no other fault. There 20+240 s
// printer_paused and 120 s sheet_in_path moved nothing; cleanup + replay did.
static bool cloudMisprintSeen=false,cloudMisprintHalt=false;
static bool cloudPollPaper(bool force=false) {
  static uint32_t queriedAt=0;
  if(!force&&queriedAt&&uint32_t(millis()-queriedAt)<500)return true;
  uint8_t buffer[134];
  if(!captExchange(buffer,sizeof(buffer),CloudOwner,0xA0A1))return false;
  CaptStatus::PaperSources sources;
  if(!CaptStatus::paperSources(buffer,CaptStatus::word(buffer+2),sources))return false;
  queriedAt=millis();return true;
}
static bool cloudCounters(unsigned *c) {
  uint32_t waitStart=millis();bool waited=false;
  static bool clearSent=false; // per fault episode, across calls
  while(true){
    if(!strcmp(jobSnapshot().request,"cancel_requested"))return false;
    if(!cloudCommand(0xA0A8)||Prepared::u16(cloudBuffer+2)<40)return false;
    for(int i=0;i<4;++i)c[i]=Prepared::u16(cloudBuffer+18+i*2);
    if(cloudTracking&&!cloudRecovery.observe(c[3]))return false;
    unsigned done=cloudRecovery.confirmed;
    portENTER_CRITICAL(&cloudLock);cloudView.completed=done;portEXIT_CRITICAL(&cloudLock);
    auto j=jobSnapshot();if(j.active&&(!strcmp(j.source,"cloud")||ippBusy.load())){jobProgress(j.total,done);jobRecoveryProgress(cloudRecovery);}
    auto flags=CaptStatus::decode(cloudBuffer);
    if(!cloudPollPaper())return false;
    // Cloud renderer selects Cassette 1. General A0A8 does not reliably keep
    // paper_required set while this source is empty; A0A1 is authoritative.
    // An empty input tray must not starve the front of a sheet already in
    // the duplex path. Real paper-request/jam/cover flags still block.
    int paper=captPaperPresent(1);
    bool paperBlocked=paper!=1&&!(paper==0&&cloudTracking&&cloudCompletingDuplex);
    bool misprint=cloudBuffer[16]&0x80;
    bool blocked=flags.service||flags.jam||flags.cover||flags.paper||misprint||paperBlocked;
    // Canon ClearErrorMisprint: acknowledge latched errors even while the
    // jam flag remains set. Printer sensors decide whether recovery can proceed.
    // ponytail: cloud session only; LAN CAPT driver owns its recovery commands.
    bool clearError=cloudBuffer[13]&0x4f;
    bool clearMisprint=misprint&&!(cloudBuffer[12]&4);
    // One clear per fault episode, only with the engine stopped: no 0x84
    // processing bits, and no sheet in the path unless a jam/paper/misprint
    // flag says it stopped there. Repeated clears preceded USB loss (Máy 2,
    // 26/12). The episode ends when the bits drop; opening the cover re-arms.
    if(!(clearError||clearMisprint)||flags.cover)clearSent=false;
    bool idle=!(cloudBuffer[12]&0x84)&&((c[1]==c[3]&&c[2]==c[3])||flags.jam||flags.paper||misprint);
    static unsigned frozen[4];static uint32_t haltAt;
    if(memcmp(frozen,c,sizeof(frozen))){memcpy(frozen,c,sizeof(frozen));cloudMisprintSeen=false;}
    cloudMisprintSeen|=misprint&&cloudTracking&&!strcmp(j.source,"cloud");
    bool halt=cloudMisprintSeen&&!(cloudBuffer[12]&0x84)&&!(flags.service||flags.jam||flags.cover||flags.paper||paperBlocked);
    if(halt&&!cloudMisprintHalt)haltAt=millis();
    cloudMisprintHalt=halt;
    if(cloudTracking&&j.printerSession&&j.sessionEpoch==printerEpoch.load()&&
       !flags.service&&!flags.cover&&paper==1&&(clearError||clearMisprint)&&idle&&!clearSent){
      clearSent=true;
      if((clearError&&!cloudCommand(0xE0A2))||(clearMisprint&&!cloudCommand(0xE0A3)))return false;
      // Re-read status; an ACK alone never means paper is available or ready.
    }
    // Halted 30 s (counters frozen): fail now; the caller's stage is recorded
    // and the recovery loop cleans the session, replaying from confirmed sheets.
    if(halt&&uint32_t(millis()-haltAt)>=30000){captEvent('m',{int32_t(c[0]),int32_t(c[1]),int32_t(c[2]),int32_t(c[3])});return false;}
    if(flags.service)cloudCommand(0xA2A2);
    if(!blocked){
      if(waited)cloudFaultTime+=uint32_t(millis()-waitStart);
      if(waited&&!strcmp(j.state,"waiting_printer")){
        portENTER_CRITICAL(&jobLock);strcpy(currentJob.state,"printing");portEXIT_CRITICAL(&jobLock);cloudState("printing");
      }
      return true;
    }
    portENTER_CRITICAL(&jobLock);strcpy(currentJob.state,"waiting_printer");portEXIT_CRITICAL(&jobLock);
    waited=true;cloudState("waiting_printer","Fix printer fault; printing continues automatically when ready","printer_fault");
    if(paperBlocked)cloudState("waiting_printer",paper==0?"Cassette 1 empty; load paper and close tray; keeping current CAPT session":"Cassette 1 sensor unavailable; waiting for a fresh reading",paper==0?"paper_required":"paper_status_unknown");
    cloudHeartbeat();vTaskDelay(pdMS_TO_TICKS(200));
  }
}
static bool cloudWait(unsigned counter,unsigned value,uint32_t limit,bool exact=false) {
  uint32_t start=millis();unsigned c[4];bool paused=false;
  do { uint32_t before=cloudFaultTime;if(!cloudCounters(c))return false;start+=uint32_t(cloudFaultTime-before);
    if(c[counter]>=value){if(paused)cloudState("printing");return !exact || c[counter]==value;}
    cloudHeartbeat();vTaskDelay(pdMS_TO_TICKS(200));
    // A started, unfinished sheet with no fault flag (cloudCounters returned)
    // is a printer pause, e.g. cooling, not a lost session: allow 4 more min.
    // Not after a misprint halted the engine: nothing resumed there (27/12);
    // cloudCounters ends that wait after 30 s halted.
    if(!paused&&!cloudMisprintHalt&&c[1]>c[3]&&uint32_t(millis()-start)>=limit){
      paused=true;limit+=240000;captEvent('p',{int32_t(counter),int32_t(value),int32_t(c[0]),int32_t(c[1]),int32_t(c[2]),int32_t(c[3])});
      cloudState("waiting_printer","Printer paused with a sheet in progress and no fault flag; waiting up to 4 more minutes","printer_paused");
    }
  }while(cloudMisprintHalt||uint32_t(millis()-start)<limit);
  return false;
}
static bool cloudInfo(unsigned id,unsigned stage,unsigned page) {
  uint8_t b[72]={};cloudPut32(b+4,page);b[16]=stage;b[17]=1;cloudPut16(b+18,id);cloudPut16(b+20,65116);cloudPut16(b+22,65116);
  time_t now=time(nullptr);struct tm t;localtime_r(&now,&t);cloudPut16(b+24,t.tm_year+1900);
  b[26]=t.tm_mon;b[27]=t.tm_mday;b[28]=t.tm_hour;b[29]=t.tm_min;b[30]=t.tm_sec;b[31]=1;
  return cloudCommand(0xE1A1,b,sizeof(b));
}
// Pause only before the next page. Already buffered pages can still exit.
static bool cloudCheckpoint() {
  while(true){
    auto j=jobSnapshot();
    if(!strcmp(j.request,"cancel_requested"))return false;
    if(!strcmp(j.request,"resume_requested")) {
      portENTER_CRITICAL(&jobLock);if(currentJob.matches(j.id)){currentJob.request[0]=0;strcpy(currentJob.state,"printing");}portEXIT_CRITICAL(&jobLock);
      cloudState("printing");return true;
    }
    if(strcmp(j.request,"pause_requested"))return true;
    portENTER_CRITICAL(&jobLock);if(currentJob.matches(j.id))strcpy(currentJob.state,"paused");portEXIT_CRITICAL(&jobLock);
    cloudState("paused");unsigned c[4];if(!cloudCounters(c))return false;
    jobProgress(j.total,cloudRecovery.confirmed);vTaskDelay(pdMS_TO_TICKS(250));
  }
}
// Same-USB replay requires verified buffer cleanup, not merely a Ready flag.
static bool cloudRequestUSBRepair() {return captRequestUSBRepair(CloudOwner);}
static bool cloudResetInterruptedSession(bool transportReset=false) {
  auto j=jobSnapshot();auto usb=readUSB();
  if(!j.active||strcmp(j.source,"cloud")||j.stopping()||!j.printerSession||
     j.sessionEpoch!=printerEpoch.load()||!usb.connected||!usb.responsive||usb.recovering)return false;
  if(!cloudPollPaper(true)||captPaperPresent(1)!=1)return false;
  if(!cloudCommand(0xA0A8)||Prepared::u16(cloudBuffer+2)<40)return false;
  auto f=CaptStatus::decode(cloudBuffer);
  // An interrupted CAPT session can retain processing/printing bits even when
  // the panel is Ready. GoOffline + verified cleanup below ends that session;
  // requiring those bits to clear first deadlocks recovery.
  if(f.service||f.jam||f.cover||f.paper)return false;
  // Discard while a started sheet was still in the path wasted it and
  // preceded wedged printers. Wait, bounded, until started==completed.
  // Not when a misprint halted the engine: 120 s moved nothing and the
  // cleanup after it succeeded with the sheet still counted (Máy 1 27/12).
  bool halted=cloudMisprintHalt&&!(Prepared::u16(cloudBuffer+12)&0x84);
  for(uint32_t at=millis();!halted&&Prepared::u16(cloudBuffer+20)!=Prepared::u16(cloudBuffer+24)&&uint32_t(millis()-at)<120000;){
    cloudState("waiting_printer","Waiting for the sheet in progress to leave the printer before cleanup","sheet_in_path");
    cloudHeartbeat();vTaskDelay(pdMS_TO_TICKS(500));
    if(jobSnapshot().stopping()||!cloudCommand(0xA0A8)||Prepared::u16(cloudBuffer+2)<40)return false;
    f=CaptStatus::decode(cloudBuffer);if(f.service||f.jam||f.cover||f.paper)return false;
  }
  bool empty=!(Prepared::u16(cloudBuffer+12)&0x84);
  for(unsigned i=0;i<4;++i)empty=empty&&!Prepared::u16(cloudBuffer+18+i*2);
  // Acknowledged USB reset can clear counters. Require a fresh idle/empty
  // engine before retaining the last confirmed whole-sheet checkpoint.
  if(!cloudRecovery.observe(Prepared::u16(cloudBuffer+24))&&!(transportReset&&empty))return false;
  jobProgress(j.total,cloudRecovery.confirmed);jobRecoveryProgress(cloudRecovery);
  // The interrupted reservation may have expired; acquire a fresh one before
  // discarding this job's remaining buffer under the exclusive cloud owner.
  uint8_t reservation[8]={0,0,30};
  if(!cloudCommand(0xA3A2)||!cloudCommand(0xA2A0,reservation,8)||Prepared::u16(cloudBuffer+2)!=8)return false;
  jobPrinterSession(Prepared::u16(cloudBuffer+6));
  if(!cancelCapt(CloudOwner,false)||!cloudCommand(0xA0A8)||Prepared::u16(cloudBuffer+2)<40)return false;
  f=CaptStatus::decode(cloudBuffer);
  if(f.service||f.jam||f.cover||f.paper||(Prepared::u16(cloudBuffer+12)&0x84))return false;
  for(unsigned i=0;i<4;++i)if(Prepared::u16(cloudBuffer+18+i*2))return false;
  return true;
}
static bool cloudPrint(const Prepared::Job &job,unsigned base=0) {
  cloudTracking=false;cloudPreflight=true;cloudCompletingDuplex=false;cloudMisprintSeen=cloudMisprintHalt=false;
  captSelectPaper(1); // Cloud jobs explicitly select Cassette 1 below.
  if(!cloudCommand(0xA1A1) || Prepared::u16(cloudBuffer+2)<8 || Prepared::u16(cloudBuffer+6)!=0x2A94)return cloudPrintFailed("preflight_model",0,0);
  // Read-only preflight: an unfinished old session is not a paper/cover fault.
  // Keep observing it; no USB epoch change is needed if its counters catch up.
  unsigned c[4];bool waiting=false;
  while(true){
    if(!cloudCheckpoint())return false;
    if(!cloudCounters(c))return cloudPrintFailed("preflight_status",0,0);
    if((c[0]==c[1]&&c[0]==c[2]&&c[0]==c[3])||!(Prepared::u16(cloudBuffer+12)&0x84))break;
    char message[128];snprintf(message,sizeof(message),"Previous CAPT session unfinished (%u/%u/%u/%u); monitoring printer counters; keep power connected",c[0],c[1],c[2],c[3]);
    portENTER_CRITICAL(&jobLock);strcpy(currentJob.state,"waiting_printer");portEXIT_CRITICAL(&jobLock);
    cloudState("waiting_printer",message,"previous_session");waiting=true;
    cloudHeartbeat();vTaskDelay(pdMS_TO_TICKS(200));
  }
  if(waiting){portENTER_CRITICAL(&jobLock);strcpy(currentJob.state,"printing");portEXIT_CRITICAL(&jobLock);cloudState("printing");}
  cloudPreflight=false;
  uint8_t reservation[8]={0,0,30};
  if(!cloudCommand(0xA3A2)||!cloudCommand(0xA2A0,reservation,8)||Prepared::u16(cloudBuffer+2)!=8)return cloudPrintFailed("reservation",0,0);
  unsigned id=Prepared::u16(cloudBuffer+6);
  jobPrinterSession(id);
  uint8_t init[16]={};cloudPut32(init,0xADEADBEE);
  if(!cloudInfo(id,1,0)||!cloudCommand(0xE0A3)||!cloudCommand(0xE0A2)||!cloudCommand(0xE0A4)||!cloudCommand(0xE0A5,init,16))return cloudPrintFailed("session_init",0,0);
  cloudRecovery.started=true;cloudTracking=true;
  unsigned number=0,seen=~0u;uint32_t polled=0,moved=millis();
  for(size_t index=base;index<job.plan.size();++index) {
    auto side=job.plan[index];
    cloudCompletingDuplex=side.flag==2;
    if(!cloudCheckpoint())return false;
    // ponytail: at most two unfinished impressions after the 20/12 bulk stall;
    // widen only after real USB traces establish the printer's buffer credits.
    ++number;uint32_t sideAt=millis();
    // Duplex pre-stage (user-accepted risk, 27/12, ~0.5 s pick gap): a new
    // sheet's back may be sent while the sheet in the path has not started its
    // front, so it is fired before that front leaves. A third unfinished
    // impression only here, previous sheet completed; fronts keep two (20/12).
    bool early=number>2&&side.flag!=2&&job.plan[index-1].flag==2&&cloudCounters(c)&&c[1]+1<number&&c[3]+3>=number;
    if(!early&&number>2 && !cloudWait(3,number-2,60000))return cloudPrintFailed("pipeline_wait",base+number,side.page+1,0,0,number-2);
    // Otherwise a new sheet waits until the previous sheet is out (page_out).
    // Every C0A0 NAK on 2026122002/2026122601 (Máy 1 24-26/12, Máy 3 24/12)
    // streamed it while the previous front printed; captdriver also waits
    // page_out. The same sheet's front still follows its back at once.
    if(!early&&number>1 && side.flag!=2 && !cloudWait(2,number-1,60000))
      return cloudPrintFailed("sheet_out_wait",base+number,side.page+1,0,0,number-1);
    if(!cloudCheckpoint())return false;
    uint32_t rasterAt=millis();
    const auto &page=job.pages[side.page];uint8_t params[64];memcpy(params,page.parameters,64);
    params[8]=2;params[9]=(params[9]&~6)|side.flag;params[10]=1;params[40]=1;
    uint8_t source[8]={2,1,0xB0,9,0xB3,13,1,uint8_t(params[9]&8)};
    if(!cloudCommand(0xE1A9,source,8)||Prepared::u16(cloudBuffer+2)!=6||Prepared::u16(cloudBuffer+4)!=0x100||
       !cloudCommand(0xD0A9,params,64,false))return cloudPrintFailed("page_parameters",base+number,side.page+1);
    unsigned bandNumber=0;
    for(auto band:page.bands){++bandNumber;
      // Poll status between bands (captdriver polls while streaming), at most
      // every 500 ms, 50 ms while pre-staging. A started sheet idle for 10 s
      // waits here in the status loop, not inside a C0A0 the printer NAKs for 30 s.
      if(number>1&&uint32_t(millis()-polled)>=(early?50u:500u)){
        polled=millis();if(!cloudCounters(c))return cloudPrintFailed("raster_status",base+number,side.page+1,bandNumber);
        // The front started before this back was sent: stop at this band and
        // hold the rest until that front is out; never stream through it (26/12).
        if(early&&c[1]+1>=number){
          captEvent('h',{int32_t(base+number),int32_t(bandNumber),int32_t(c[0]),int32_t(c[1]),int32_t(c[2]),int32_t(c[3])});
          if(!cloudWait(2,number-1,60000))return cloudPrintFailed("sheet_out_wait",base+number,side.page+1,bandNumber,0,number-1);
          early=false;polled=moved=millis();
        }else if(c[1]+c[2]+c[3]!=seen){seen=c[1]+c[2]+c[3];moved=millis();}
        else if(c[1]>c[3]&&uint32_t(millis()-moved)>=10000){
          captEvent('w',{int32_t(base+number),int32_t(bandNumber),int32_t(c[0]),int32_t(c[1]),int32_t(c[2]),int32_t(c[3])});
          if(!cloudWait(3,c[3]+1,60000))return cloudPrintFailed("raster_stall",base+number,side.page+1,bandNumber,0,c[3]+1);
          moved=millis();
        }
      }
      for(size_t p=0;p<band.size;p+=4092)
      if(!cloudCommand(0xC0A0,band.data+p,min(size_t(4092),band.size-p),false))return cloudPrintFailed("raster",base+number,side.page+1,bandNumber,p);}
    if(!cloudCommand(0xC0A4,nullptr,0,false))return cloudPrintFailed("raster_end",base+number,side.page+1);
    uint32_t endAt=millis();
    if(!cloudWait(0,number,20000,true))return cloudPrintFailed("decode_wait",base+number,side.page+1,0,0,number);
    if(!cloudInfo(id,2,number))return cloudPrintFailed("page_info",base+number,side.page+1);
    if(!cloudCheckpoint())return false;
    uint8_t n[2];cloudPut16(n,number);
    if(!cloudCommand(0xE0A7,n,2)||!cloudInfo(id,6,number))return cloudPrintFailed("page_start",base+number,side.page+1);
    // Gap source, measured not tuned (2026122603 slow-pick report): admission
    // waits, E1A9..last C0A0, C0A4..E0A7. 's' events time page_out and pick.
    captEvent('t',{int32_t(base+number),int32_t(rasterAt-sideAt),int32_t(endAt-rasterAt),int32_t(millis()-endAt)});
    portENTER_CRITICAL(&cloudLock);cloudView.submitted=base+number;portEXIT_CRITICAL(&cloudLock);cloudHeartbeat();
  }
  if(!cloudWait(3,number,60000)||!cloudInfo(id,4,number))return cloudPrintFailed("completion_wait",base+number,0,0,0,number);
  uint8_t release[2];cloudPut16(release,id);return cloudCommand(0xE0A9,release,2)||cloudPrintFailed("release",base+number,0);
}
static void cloudTask(void *) {
  Preferences journal;
  if(!journal.begin("print-cloud",false)){cloudState("blocked","Cannot open durable journal");vTaskDelete(nullptr);return;}
  String id,lease,state,error;bool deleteAfterAck=false;
  auto persist=[&]() {
    auto v=cloudSnapshot();String value="{\"id\":"+jsonString(id)+",\"lease\":"+jsonString(lease)+",\"state\":"+jsonString(state)+
      ",\"error\":"+jsonString(error)+",\"total\":"+v.total+",\"completed\":"+v.completed+"}";
    return journal.putString("job",value)==value.length();
  };
  String saved=journal.getString("job","");
  if(saved.length()) {
    auto *j=cJSON_Parse(saved.c_str());id=cloudText(j,"id");lease=cloudText(j,"lease");state=cloudText(j,"state");error=cloudText(j,"error");
    if(!cloudIdentifier(id)||!cloudIdentifier(lease,16,128)||(state!="completed"&&state!="failed"&&state!="uncertain"&&state!="resolved")) {
      cJSON_Delete(j);cloudState("blocked","Invalid journal; manual recovery required");vTaskDelete(nullptr);return;
    }
    auto total=cJSON_GetObjectItem(j,"total"),completed=cJSON_GetObjectItem(j,"completed");
    portENTER_CRITICAL(&cloudLock);strlcpy(cloudView.job,id.c_str(),sizeof(cloudView.job));
    cloudView.progressKnown=state=="completed";cloudView.total=cJSON_IsNumber(total)?total->valueint:0;cloudView.completed=cJSON_IsNumber(completed)?completed->valueint:0;portEXIT_CRITICAL(&cloudLock);
    cloudNeedsInspection.store(state=="uncertain");jobBegin(id.c_str(),"cloud",true);jobProgress(cloudSnapshot().total,cloudSnapshot().completed);jobFinish(state.c_str());cJSON_Delete(j);
  }

  while(true) {
      if(state=="uncertain" && (cloudResolve.exchange(false)||jobSnapshot().stopping())) {
        auto old=jobSnapshot();deleteAfterAck=old.deleteAfterStop;
        if(old.stopping()){cancelCapt(CloudOwner);releaseCapt(CloudOwner);}
        cloudNeedsInspection.store(false);jobFinish(old.stopping()?"cancelled":"resolved");state="resolved";error=old.stopping()?"Operator discarded interrupted job; no data resent; inspect CAPT cleanup result":"Operator inspected printer; no automatic reprint";
        if(!persist()){cloudState("blocked","Cannot persist resolution");vTaskDelete(nullptr);return;}
      }
    if(!stationSettings.cloudEnabled){vTaskDelay(pdMS_TO_TICKS(1500));continue;}
    if(WiFi.status()!=WL_CONNECTED || time(nullptr)<1700000000){cloudState("connecting","Waiting for Wi-Fi / trusted clock");vTaskDelay(pdMS_TO_TICKS(1000));continue;}
    if(id.length())cloudState(state.c_str(),error.c_str());
    bool online=cloudHeartbeat(true);
    if(!online){auto code=cloudSnapshot().heartbeatHttp;String message=String("Heartbeat failed (HTTP ")+code+")";cloudState(code==0?"connecting":"server_error",code==0?"Waiting for initial heartbeat":message.c_str());vTaskDelay(pdMS_TO_TICKS(250));continue;}
    if(!id.length()) {
      auto recovered=cloudSnapshot();
      if(!strcmp(recovered.state,"connecting") ||
         (!strcmp(recovered.state,"server_error") && !strncmp(recovered.error,"Heartbeat failed (HTTP ",22)))
        cloudState("idle");
    }
    if(id.length()) {
      auto v=cloudSnapshot();String response;
      String event="{\"schema\":1,\"state\":"+jsonString(state)+",\"error\":"+jsonString(error)+",\"progress_known\":"+(v.progressKnown?"true":"false")+",\"total\":"+v.total+",\"completed\":"+v.completed+"}";
      int code=cloudPost("/jobs/"+id+"/events",event,response,lease);
      if(code==204 && state!="uncertain") {
        if(!journal.remove("job")){cloudState("blocked","Cannot clear acknowledged journal");vTaskDelete(nullptr);return;}
        if(deleteAfterAck){if(!jobSnapshot().needsCleanup())jobCommand(id,"delete");deleteAfterAck=false;}
        id="";lease="";state="";error="";
        portENTER_CRITICAL(&cloudLock);cloudView.job[0]=0;cloudView.progressKnown=false;cloudView.total=cloudView.completed=cloudView.submitted=0;portEXIT_CRITICAL(&cloudLock);
      }
    }else if(!ippBusy.load() && !firmwareCheckPending.load() && !jobSnapshot().needsCleanup() && captFresh() && !captFault() && readUSB().connected && readUSB().responsive && !readUSB().recovering && !captTCPState.load() && strcmp(jobSnapshot().state,"uncertain") && strcmp(jobSnapshot().state,"waiting_printer")) {
      cloudClaiming.store(true);
      struct ClaimGuard {~ClaimGuard(){cloudClaiming.store(false);}} claimGuard;
      if(firmwareCheckPending.load()){vTaskDelay(pdMS_TO_TICKS(100));continue;}
      String response,detail;int code=cloudClaim(response,detail);
      if(code==200) {
        auto *j=cJSON_Parse(response.c_str());id=cloudText(j,"id");lease=cloudText(j,"lease");String hash=cloudText(j,"sha256"),title=cloudText(j,"title");if(title.length()>128)title="";
        auto *n=cJSON_GetObjectItem(j,"bytes");double bytes=cJSON_IsNumber(n)?n->valuedouble:0;
        bool valid=cloudIdentifier(id)&&cloudIdentifier(lease,16,128)&&cloudText(j,"format")=="espjob-v1"&&hash.length()==64&&bytes>=16&&bytes<=Prepared::Limit&&bytes==size_t(bytes);
        for(char c:hash)if(!isxdigit(uint8_t(c))||isupper(uint8_t(c)))valid=false;
        cJSON_Delete(j);
        if(!valid){id="";lease="";cloudState("server_error","Invalid claim response");vTaskDelay(pdMS_TO_TICKS(5000));continue;}
        portENTER_CRITICAL(&cloudLock);strlcpy(cloudView.job,id.c_str(),sizeof(cloudView.job));cloudView.progressKnown=false;cloudView.total=cloudView.completed=cloudView.submitted=0;portEXIT_CRITICAL(&cloudLock);
        state="failed";error="Interrupted before USB; no pages sent";
        if(!persist()){cloudState("blocked","Cannot persist claimed job");vTaskDelete(nullptr);return;}
        cloudWorking.store(true);cloudState("downloading");
        auto *data=static_cast<uint8_t *>(ps_malloc(size_t(bytes)));Prepared::Job job;
        bool downloaded=data&&cloudDownload(id,lease,data,size_t(bytes),hash);
        bool validData=downloaded&&Prepared::parse(data,size_t(bytes),job);
        String preparationError;
        if(!data)preparationError="PSRAM allocation failed; no pages sent";
        else if(!downloaded){auto v=downloadSnapshot();preparationError=String("Download ")+v.phase+": "+v.received+"/"+v.expected+" bytes; HTTP "+v.http+"; try "+v.attempt+"; no pages sent";}
        else if(!validData)preparationError="ESPJOB format validation failed after verified download; no pages sent";
        bool acquired=false;
        if(validData) {
          cloudState("waiting_printer");
          while(!(acquired=claimCapt(CloudOwner))) {cloudHeartbeat();vTaskDelay(pdMS_TO_TICKS(200));}
        }
        if(validData && acquired) {
          portENTER_CRITICAL(&cloudLock);cloudView.total=job.plan.size();cloudView.progressKnown=true;portEXIT_CRITICAL(&cloudLock);
          cloudNeedsInspection.store(true);state="uncertain";error="USB submission may have started; inspect before reprinting";
          if(!persist()){free(data);releaseCapt(CloudOwner);cloudState("blocked","Cannot persist before USB");vTaskDelete(nullptr);return;}
          jobBegin(id.c_str(),"cloud",true);jobMetadata(title.c_str(),"Web server","web");jobProgress(job.plan.size(),0);
          std::vector<uint8_t> flags;for(auto side:job.plan)flags.push_back(side.flag);
          cloudRecovery.begin(id.c_str(),flags,printerEpoch.load());jobRecoveryProgress(cloudRecovery);
          cloudState("printing");bool done=cloudPrint(job);
          while(!done){
            cloudTracking=false;releaseCapt(CloudOwner);
            auto control=jobSnapshot();if(!strcmp(control.request,"cancel_requested"))break;
            portENTER_CRITICAL(&jobLock);strcpy(currentJob.state,"waiting_printer");portEXIT_CRITICAL(&jobLock);
            cloudState("waiting_printer",cloudPreflight?"USB/CAPT preflight unavailable; waiting for printer response; no new page sent":"CAPT session interrupted; waiting for Ready and verified buffer cleanup to recover incomplete sheet",cloudPreflight?"preflight_unavailable":"session_interrupted");
            bool ready=false,bufferCleared=false,repairRequested=false;uint32_t recoveryAt=millis(),resetAt=recoveryAt-5000;
            while(!ready){
              control=jobSnapshot();if(!strcmp(control.request,"cancel_requested"))break;
              auto usb=readUSB();
              // A wedged LBP3300 NAKs all bulk OUT, STALLs class reset and
              // stayed so until power-cycled (02/11 replug, 25/12, 26/12).
              // ponytail: say so after 2 min; add relay control for auto power-cycle.
              if(!captFresh()&&captLastError.load()==ESP_ERR_TIMEOUT){
                bool wedged=uint32_t(millis()-recoveryAt)>=120000;
                cloudState("waiting_printer",wedged?"Printer stopped accepting USB/CAPT data for 2 min and rejects USB reset; power-cycle the printer once, printing resumes from the last confirmed sheet":
                  "USB/CAPT bulk timed out; physical printer fault not verified; waiting for transport recovery",wedged?"printer_power_cycle":"capt_transport");
              }
              // ponytail: one class reset per interruption; unsupported/reset
              // failures stay visible instead of cycling USB power indefinitely.
              if(!repairRequested&&!cloudPreflight&&usb.connected&&usb.responsive&&!usb.recovering&&
                 !captFresh(3000)&&uint32_t(millis()-recoveryAt)>=3000&&captLastError.load()==ESP_ERR_TIMEOUT)
                repairRequested=cloudRequestUSBRepair();
              bool available=usb.connected&&usb.responsive&&!usb.recovering&&captFresh()&&!captFault();
              if(available&&!cloudPreflight&&printerEpoch.load()==cloudRecovery.epoch&&uint32_t(millis()-resetAt)>=5000){
                resetAt=millis();
                if(claimCapt(CloudOwner)){bufferCleared=cloudResetInterruptedSession(repairRequested&&printerRepair.load()==3);releaseCapt(CloudOwner);}
              }
              ready=available&&(cloudPreflight||bufferCleared||printerEpoch.load()!=cloudRecovery.epoch);
              if(!ready){cloudHeartbeat();vTaskDelay(pdMS_TO_TICKS(200));}
            }
            if(!ready)break;
            while(!claimCapt(CloudOwner)){cloudHeartbeat();vTaskDelay(pdMS_TO_TICKS(50));}
            if(!cloudRecovery.restart(printerEpoch.load(),bufferCleared))break;
            portENTER_CRITICAL(&jobLock);strcpy(currentJob.state,"printing");portEXIT_CRITICAL(&jobLock);
            cloudState("printing");done=cloudPrint(job,cloudRecovery.base);
          }
          cloudTracking=false;
          if(done){cloudNeedsInspection.store(false);state="completed";error="";}
          auto stopped=jobSnapshot();
          if(!done&&stopped.stopping()){
            bool cleared=cancelCapt(CloudOwner);
            state="resolved";error=cleared?"Operator cancelled; CAPT buffer cleanup acknowledged; fed paper may still exit":"Operator cancelled; CAPT cleanup unverified; inspect printer before retry";cloudNeedsInspection.store(false);deleteAfterAck=stopped.deleteAfterStop;
          }
          jobFinish(done?"completed":stopped.stopping()?"cancelled":"uncertain");
          releaseCapt(CloudOwner);
        }else {state="failed";error=preparationError;}
        free(data);
        if(!persist()){cloudState("blocked","Cannot persist outcome; journal retained");vTaskDelete(nullptr);return;}
        cloudWorking.store(false);
      }else if(code==204)cloudState("idle");
      else {String message=String("Claim failed (HTTP ")+code+"; "+detail+")";cloudState("server_error",message.c_str());}
    }
    vTaskDelay(pdMS_TO_TICKS(500));
  }
}
// OTA may reboot with an ended job's CAPT session unverified; carry that duty
// across reboots until a verified cleanup clears it.
static bool captCleanupCarry(bool needed) {
  Preferences p;bool ok=p.begin("print-capt",false)&&(needed?p.putBool("cleanup",true):!p.isKey("cleanup")||p.remove("cleanup"));
  p.end();return ok||!needed;
}
// Boot, before LAN/IPP/cloud start: restore the duty as an ended, unverified job.
static void captCleanupRestore() {
  Preferences p;if(!p.begin("print-capt",false))return;
  if(p.getBool("cleanup",false)){
    jobBegin("capt-cleanup","lan",true);jobFinish("cancelled");
    portENTER_CRITICAL(&jobLock);strcpy(currentJob.printerCancel,"unverified");portEXIT_CRITICAL(&jobLock);
  }
  p.end();
}
static std::atomic<bool> discardOrphanRequested{false};
static constexpr uint32_t CaptStatusOwner=0xFFFFFFFD;
static void captStatusTask(void *) {
  uint8_t buffer[134];unsigned previous=~0U;CaptRecovery::Retry repairRetry;uint32_t cleanupAt=millis()-15000;
  while(true){
    if(readUSB().responsive && claimCapt(CaptStatusOwner)){
      if(discardOrphanRequested.load()){
        auto old=jobSnapshot();
        if(!old.id[0]&&!cloudBusy()&&!cloudClaiming.load()&&!captTCPState.load()&&!cloudSnapshot().job[0]){
          discardOrphanRequested.store(false);jobBegin("discard-orphan","lan",true);jobFinish("uncertain");
          uint8_t reservation[8]={0,0,30};
          bool reserved=captExchange(buffer,sizeof(buffer),CaptStatusOwner,0xA3A2)&&
            captExchange(buffer,sizeof(buffer),CaptStatusOwner,0xA2A0,reservation,8)&&Prepared::u16(buffer+2)==8;
          if(reserved)jobPrinterSession(Prepared::u16(buffer+6));
          bool cleared=cancelCapt(CaptStatusOwner);jobFinish("cancelled");
          if(!reserved||!cleared){portENTER_CRITICAL(&jobLock);strcpy(currentJob.printerCancel,"unverified");portEXIT_CRITICAL(&jobLock);}
        }
      }
      auto pending=jobSnapshot();
      if(!pending.active&&pending.stopping()&&(!strcmp(pending.source,"lan")||!strcmp(pending.state,"cancelled")||!strcmp(pending.state,"failed"))){
        bool cleared=cancelCapt(CaptStatusOwner);jobFinish("cancelled");if(cleared&&pending.deleteAfterStop)jobCommand(pending.id,"delete");
      }
      if(!cloudBusy()&&!cloudClaiming.load()&&!captTCPState.load()&&uint32_t(millis()-cleanupAt)>=15000&&jobSnapshot().cleanupPending()){
        cleanupAt=millis();if(captRetryCleanup(CaptStatusOwner)){captCleanupCarry(false);Serial.println("CAPT cleanup verified for ended job; no data resent");}
      }
      bool statusOK=captExchange(buffer,sizeof(buffer),CaptStatusOwner,0xA0A8) && CaptStatus::word(buffer+2)>=40;
      if(statusOK){
        captVerifyUSBRepair(buffer,CaptStatus::word(buffer+2));
        auto f=CaptStatus::decode(buffer);unsigned code=0,sub=0;char service[24]="unknown";
        if(f.service && captExchange(buffer,sizeof(buffer),CaptStatusOwner,0xA2A2) && CaptStatus::word(buffer+2)>=12 && buffer[5]){
          code=CaptStatus::word(buffer+8);sub=CaptStatus::word(buffer+10);snprintf(service,sizeof(service),"E%03X %04X",code,sub);
        }
        unsigned key=f.service|f.jam<<1|f.cover<<2|f.paper<<3|f.toner<<4|code<<8;
        if(key!=previous){Serial.printf("CAPT status service=%u code=%s jam=%u cover=%u paper=%u toner=%u completed=%u\n",f.service,service,f.jam,f.cover,f.paper,f.toner,f.completed);previous=key;}
      }
      if(statusOK)captExchange(buffer,sizeof(buffer),CaptStatusOwner,0xA0A1);
      releaseCapt(CaptStatusOwner);
      auto u=readUSB();
      // The status owner can repair idle/preflight/LAN interruptions, not only cloud printing.
      // Fresh paper/jam/cover errors are never treated as lost bulk transport.
      if(repairRetry.due(millis(),captFresh(3000),u.connected&&u.responsive,
          captLastError.load()==ESP_ERR_TIMEOUT,captFault(),u.recovering||firmwareCheckPending.load()||
          printerRepair.load()==1||printerRepair.load()==2)){
        if(captRequestUSBRepair(CaptStatusOwner)){repairRetry.queued(millis());Serial.println("CAPT stale bulk timeout: queued printer-class recovery");}
      }
    }
    vTaskDelay(pdMS_TO_TICKS(500));
  }
}
static void startCloud() {
  restoreQueueCommand();
  if(healthy && xTaskCreate(captStatusTask,"printer-status",8192,nullptr,1,nullptr)!=pdPASS)Serial.println("CAPT status task failed");
  if(!stationSettings.cloudEnabled)return;
  if(!healthy){cloudState("blocked","Station self-test failed");return;}
  // TLS contexts overlap for realtime telemetry and job downloads. Keep their
  // buffers in PSRAM; install allocator before either HTTPS task starts.
  if(!psramFound() || mbedtls_platform_set_calloc_free(
      [](size_t count,size_t size)->void * {return heap_caps_calloc(count,size,MALLOC_CAP_SPIRAM|MALLOC_CAP_8BIT);},
      heap_caps_free)!=0){cloudState("blocked","Cannot initialize TLS PSRAM allocator");return;}
  cloudBoot=String(esp_random(),HEX)+String(esp_random(),HEX);configTime(0,0,"pool.ntp.org","time.google.com");
  if(xTaskCreate(cloudTelemetryTask,"print-telemetry",12288,nullptr,1,nullptr)!=pdPASS){cloudState("blocked","Cannot start telemetry");return;}
  if(xTaskCreate(cloudTask,"print-cloud",16384,nullptr,1,nullptr)!=pdPASS)cloudState("blocked","Cannot start cloud task");
}
