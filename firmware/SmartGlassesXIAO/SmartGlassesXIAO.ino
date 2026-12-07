// XIAO ESP32S3 Sense 用ファームウェア。LEDとボタンは実機未検証
// 必要: Arduino-ESP32 3.x(3.3.13でコンパイル確認)、ボード「XIAO_ESP32S3」
// 注意: ツール > PSRAM を「OPI PSRAM」にする(初期設定は無効で、カメラが動かない)
// 通信形式: docs/glasses-protocol.md
#include <ESP_I2S.h>
#include <ESPmDNS.h>
#include <WiFi.h>
#include <atomic>
#include "esp_camera.h"
#include "esp_http_server.h"
#include "secrets.h"

// 追加部品のピン。配線に合わせて変更する。
constexpr int LED_PIN = D0;     // 録画・録音ランプ(HIGHで点灯)
constexpr int BUTTON_PIN = D1;  // ボタン(押すとGND)

static I2SClass mic;
static bool cameraReady = false, micReady = false;
static std::atomic<int> streams{0};
static std::atomic<bool> recording{false};
static std::atomic<uint32_t> lastSync{0};
static std::atomic<uint32_t> buttonSeq{0};
static std::atomic<const char*> buttonKind{"single"};

static bool authorized(httpd_req_t* req) {
  if (strlen(GLASSES_TOKEN) == 0) return true;
  char value[160] = "";
  httpd_req_get_hdr_value_str(req, "Authorization", value, sizeof(value));
  if (String(value) == String("Bearer ") + GLASSES_TOKEN) return true;
  httpd_resp_send_err(req, HTTPD_401_UNAUTHORIZED, "unauthorized");
  return false;
}

static esp_err_t streamHandler(httpd_req_t* req) {
  if (!authorized(req)) return ESP_OK;
  if (!cameraReady) return httpd_resp_send_err(req, HTTPD_500_INTERNAL_SERVER_ERROR, "camera unavailable");
  httpd_resp_set_type(req, "multipart/x-mixed-replace;boundary=frame");
  streams++;
  esp_err_t result = ESP_OK;
  int misses = 0;  // 取得できない状態が続いたら配信を終え、Mac側に再接続させる
  while (result == ESP_OK) {
    camera_fb_t* fb = esp_camera_fb_get();
    if (!fb) {
      if (++misses >= 5) { result = ESP_FAIL; break; }
      delay(10);
      continue;
    }
    misses = 0;
    char head[96];
    int n = snprintf(head, sizeof(head), "\r\n--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n", (unsigned)fb->len);
    result = httpd_resp_send_chunk(req, head, n);
    if (result == ESP_OK) result = httpd_resp_send_chunk(req, (const char*)fb->buf, fb->len);
    esp_camera_fb_return(fb);
  }
  streams--;
  return result;
}

// 内蔵マイクの音量を上げる倍率。実測では、50cm先の声が約-47dBFSと小さく、
// アプリが発話を検出できなかった。8倍(+18dB)で約-29dBFSになる。
constexpr float MIC_GAIN = 8.0f;

// マイクの直流成分(実測で約1400)を取り除き、音量を上げる。
// 直流成分が残ると、アプリが無音を発話と誤判定する。
static void removeOffset(int16_t* samples, size_t count) {
  static float offset = 0;
  static bool primed = false;
  if (!primed && count > 0) {
    float sum = 0;
    for (size_t i = 0; i < count; i++) sum += samples[i];
    offset = sum / count;
    primed = true;
  }
  for (size_t i = 0; i < count; i++) {
    offset += (samples[i] - offset) * 0.005f;
    samples[i] = (int16_t)constrain((samples[i] - offset) * MIC_GAIN, -32768.0f, 32767.0f);
  }
}

static esp_err_t audioHandler(httpd_req_t* req) {
  if (!authorized(req)) return ESP_OK;
  if (!micReady) return httpd_resp_send_err(req, HTTPD_500_INTERNAL_SERVER_ERROR, "microphone unavailable");
  httpd_resp_set_type(req, "application/octet-stream");
  streams++;
  alignas(int16_t) static char buffer[1280];
  esp_err_t result = ESP_OK;
  int misses = 0;
  while (result == ESP_OK) {
    size_t n = mic.readBytes(buffer, sizeof(buffer));
    if (n > 0) {
      misses = 0;
      removeOffset((int16_t*)buffer, n / 2);
      result = httpd_resp_send_chunk(req, buffer, n);
    } else if (++misses >= 200) {
      result = ESP_FAIL;
    } else {
      delay(5);
    }
  }
  streams--;
  return result;
}

static esp_err_t syncHandler(httpd_req_t* req) {
  if (!authorized(req)) return ESP_OK;
  char query[32] = "", rec[4] = "0";
  httpd_req_get_url_query_str(req, query, sizeof(query));
  httpd_query_key_value(query, "rec", rec, sizeof(rec));
  recording = rec[0] == '1';
  lastSync = millis();
  char body[128];
  snprintf(body, sizeof(body), "{\"button_seq\":%u,\"button\":\"%s\",\"rssi\":%d}", (unsigned)buttonSeq.load(), buttonKind.load(), WiFi.RSSI());
  httpd_resp_set_type(req, "application/json");
  return httpd_resp_sendstr(req, body);
}

// 配信は要求を占有するため、用途ごとにサーバーを分ける。
static void serve(int port, const char* path, esp_err_t (*handler)(httpd_req_t*)) {
  httpd_config_t config = HTTPD_DEFAULT_CONFIG();
  config.server_port = port;
  config.ctrl_port = 32768 + port;
  config.stack_size = 8192;
  httpd_handle_t server = nullptr;
  if (httpd_start(&server, &config) != ESP_OK) { Serial.printf("server %d failed\n", port); return; }
  httpd_uri_t uri = {};
  uri.uri = path;
  uri.method = HTTP_GET;
  uri.handler = handler;
  httpd_register_uri_handler(server, &uri);
}

static bool startCamera() {
  camera_config_t c = {};
  c.ledc_channel = LEDC_CHANNEL_0; c.ledc_timer = LEDC_TIMER_0;
  c.pin_pwdn = -1; c.pin_reset = -1; c.pin_xclk = 10; c.pin_sccb_sda = 40; c.pin_sccb_scl = 39;
  c.pin_d7 = 48; c.pin_d6 = 11; c.pin_d5 = 12; c.pin_d4 = 14; c.pin_d3 = 16; c.pin_d2 = 18; c.pin_d1 = 17; c.pin_d0 = 15;
  c.pin_vsync = 38; c.pin_href = 47; c.pin_pclk = 13;
  c.xclk_freq_hz = 20000000;
  c.pixel_format = PIXFORMAT_JPEG;
  c.frame_size = FRAMESIZE_VGA;
  c.jpeg_quality = 12;
  c.fb_count = 2;
  c.fb_location = CAMERA_FB_IN_PSRAM;
  c.grab_mode = CAMERA_GRAB_LATEST;
  return esp_camera_init(&c) == ESP_OK;
}

static void press(const char* kind) { buttonKind = kind; buttonSeq++; }

static void updateButton() {
  static bool stable = false, raw = false, longSent = false;
  static uint32_t changed = 0, downAt = 0, upAt = 0;
  static int clicks = 0;
  uint32_t now = millis();
  bool reading = digitalRead(BUTTON_PIN) == LOW;
  if (reading != raw) { raw = reading; changed = now; }
  if (now - changed > 30 && raw != stable) {
    stable = raw;
    if (stable) { downAt = now; longSent = false; }
    else if (!longSent) { clicks++; upAt = now; }
  }
  if (stable && !longSent && now - downAt > 700) { longSent = true; clicks = 0; press("long"); }
  if (!stable && clicks > 0 && now - upAt > 350) { press(clicks > 1 ? "double" : "single"); clicks = 0; }
}

void setup() {
  Serial.begin(115200);
  pinMode(LED_PIN, OUTPUT);
  pinMode(BUTTON_PIN, INPUT_PULLUP);
  if (!psramFound()) Serial.println("PSRAM not found: Tools > PSRAM > OPI PSRAM");
  cameraReady = psramFound() && startCamera();
  if (!cameraReady) Serial.println("camera failed");
  mic.setPinsPdmRx(42, 41);
  micReady = mic.begin(I2S_MODE_PDM_RX, 16000, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO);
  if (!micReady) Serial.println("mic failed");
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  WiFi.setSleep(false);
  while (WiFi.status() != WL_CONNECTED) delay(250);
  MDNS.begin("smartglasses");
  Serial.printf("http://%s/ (smartglasses.local)\n", WiFi.localIP().toString().c_str());
  serve(80, "/sync", syncHandler);
  serve(81, "/stream", streamHandler);
  serve(82, "/audio", audioHandler);
}

void loop() {
  updateButton();
  // Macとの同期が途絶え、配信先もなければ消灯する。
  if (millis() - lastSync > 5000 && streams == 0) recording = false;
  digitalWrite(LED_PIN, recording ? HIGH : LOW);
  delay(5);
}
