/*
 * wifi_portal.cpp
 * Captive-portal WiFi provisioning implementation
 */

#include "wifi_portal.h"
#include <ArduinoJson.h>
#include "config.h"
#include "portal_page.h"

extern "C" {
#include <user_interface.h>   // wifi_station_disconnect()
}

namespace {
const unsigned long CONNECT_ATTEMPT_MS = 20000;  // give up on one join attempt
const unsigned long CONNECT_SETTLE_MS  = 1500;   // ignore failure codes this soon after begin()
const unsigned long SUCCESS_LINGER_MS  = 3000;   // keep the AP up after the page saw success
const unsigned long SUCCESS_MAX_MS     = 15000;  // ...or this long if it never polls again
const uint8_t       MAX_NETWORKS       = 20;
}

SetupPortal::SetupPortal()
    : _server(80), _state(IDLE), _reason(""), _beginPending(false),
      _successSeen(false), _stateSince(0), _lastActivity(0) {}

bool SetupPortal::run(const char* apName, const char* apPassword,
                      unsigned long idleTimeoutSec) {
    // The SDK retrying a bad password on its own makes the soft-AP hop
    // channels and drop the phone, so the portal drives every attempt itself.
    WiFi.setAutoReconnect(false);
    WiFi.mode(WIFI_AP_STA);
    wifi_station_disconnect();

    bool apUp = (apPassword && strlen(apPassword) >= 8)
                    ? WiFi.softAP(apName, apPassword)
                    : WiFi.softAP(apName);
    if (!apUp) {
        Serial.println(F("[Portal] ✗ Could not start the setup network"));
        WiFi.mode(WIFI_STA);
        return false;
    }
    delay(100);  // let the AP interface get its address
    IPAddress apIP = WiFi.softAPIP();

    // Answer every DNS query with our own address so the phone's connectivity
    // probe lands here and the OS pops the setup page up by itself.
    _dns.setErrorReplyCode(DNSReplyCode::NoError);
    _dns.start(53, "*", apIP);

    _server.on("/",            HTTP_GET,  [this]() { _handleRoot(); });
    _server.on("/api/status",  HTTP_GET,  [this]() { _handleStatus(); });
    _server.on("/api/scan",    HTTP_GET,  [this]() { _handleScan(); });
    _server.on("/api/connect", HTTP_POST, [this]() { _handleConnect(); });
    _server.onNotFound([this]() { _handleNotFound(); });
    _server.begin();

    // Scan before anyone connects, so the list is ready on first paint.
    WiFi.scanNetworks(true);

    Serial.print(F("[Portal] Setup network \""));
    Serial.print(apName);
    Serial.print(F("\" is up — join it and open http://"));
    Serial.println(apIP);

    _state = IDLE;
    _lastActivity = millis();
    bool connected = false;

    while (true) {
        _dns.processNextRequest();
        _server.handleClient();
        _pollConnection();

        unsigned long now = millis();
        if (_state == CONNECTED) {
            unsigned long held = now - _stateSince;
            if ((_successSeen && held > SUCCESS_LINGER_MS) || held > SUCCESS_MAX_MS) {
                connected = true;
                break;
            }
        } else if (_state != CONNECTING &&
                   now - _lastActivity > idleTimeoutSec * 1000UL) {
            Serial.println(F("[Portal] No activity — closing the setup network"));
            break;
        }
        delay(2);  // yields to the WiFi stack and feeds the watchdog
    }

    _server.stop();
    _dns.stop();
    WiFi.scanDelete();
    WiFi.softAPdisconnect(true);
    WiFi.mode(WIFI_STA);
    _pass = "";
    return connected;
}

// ─── Connection state machine ────────────────────────────────────────────────

void SetupPortal::_pollConnection() {
    if (_beginPending) {
        _beginPending = false;
        Serial.print(F("[Portal] Joining "));
        Serial.println(_ssid);
        WiFi.persistent(true);  // a working password must survive the reboot
        WiFi.begin(_ssid.c_str(), _pass.length() ? _pass.c_str() : nullptr);
        _stateSince = millis();
        return;
    }
    if (_state != CONNECTING) return;

    // An assigned address is the reliable "we're on" signal; status() alone
    // misreports on some ESP8266 revisions (see WifiConnection::isConnected).
    if (WiFi.localIP().isSet()) {
        _state = CONNECTED;
        _stateSince = millis();
        Serial.print(F("[Portal] ✓ Joined — IP "));
        Serial.println(WiFi.localIP());
        return;
    }

    wl_status_t st = WiFi.status();
    const char* reason = nullptr;
    if (st == WL_WRONG_PASSWORD)        reason = "auth";
    else if (st == WL_NO_SSID_AVAIL)    reason = "notfound";
    else if (st == WL_CONNECT_FAILED)   reason = "timeout";
    // status() can still hold the previous attempt's verdict for a moment.
    if (millis() - _stateSince < CONNECT_SETTLE_MS) reason = nullptr;
    else if (millis() - _stateSince > CONNECT_ATTEMPT_MS) reason = "timeout";

    if (reason) {
        wifi_station_disconnect();  // stop retrying; keeps the AP on one channel
        _state = FAILED;
        _reason = reason;
        _stateSince = millis();
        _lastActivity = millis();
        Serial.print(F("[Portal] ✗ Join failed: "));
        Serial.println(reason);
    }
}

// ─── Route handlers ──────────────────────────────────────────────────────────

void SetupPortal::_sendJson(int code, const String& body) {
    _server.sendHeader(F("Cache-Control"), F("no-store"));
    _server.send(code, F("application/json"), body);
}

void SetupPortal::_handleRoot() {
    _lastActivity = millis();
    _server.sendHeader(F("Cache-Control"), F("no-store"));
    _server.send_P(200, PSTR("text/html"), PORTAL_PAGE);
}

void SetupPortal::_handleStatus() {
    _lastActivity = millis();
    StaticJsonDocument<384> doc;
    doc["device"] = DEVICE_ID;
    doc["fw"] = FIRMWARE_VERSION;
    switch (_state) {
        case IDLE:       doc["state"] = "idle"; break;
        case CONNECTING: doc["state"] = "connecting"; break;
        case FAILED:     doc["state"] = "failed"; doc["reason"] = _reason; break;
        case CONNECTED:
            doc["state"] = "connected";
            doc["ip"] = WiFi.localIP().toString();
            _successSeen = true;
            break;
    }
    if (_state != IDLE) doc["ssid"] = _ssid;
    String out;
    serializeJson(doc, out);
    _sendJson(200, out);
}

void SetupPortal::_handleScan() {
    _lastActivity = millis();
    int n = WiFi.scanComplete();

    // A scan takes the radio off-channel, which would sink a join in progress.
    bool mayScan = (_state != CONNECTING);
    if (mayScan && n != WIFI_SCAN_RUNNING &&
        (n < 0 || _server.hasArg("refresh"))) {
        WiFi.scanDelete();
        WiFi.scanNetworks(true);
        n = WIFI_SCAN_RUNNING;
    }
    if (n == WIFI_SCAN_RUNNING) {
        _sendJson(200, F("{\"scanning\":true}"));
        return;
    }
    if (n < 0) n = 0;

    // Strongest first, one row per SSID (mesh systems advertise several
    // access points under the same name), hidden networks skipped.
    uint8_t order[MAX_NETWORKS];
    uint8_t count = 0;
    for (int i = 0; i < n; i++) {
        String ssid = WiFi.SSID(i);
        if (ssid.length() == 0) continue;
        int dup = -1;
        for (uint8_t j = 0; j < count; j++) {
            if (WiFi.SSID(order[j]) == ssid) { dup = j; break; }
        }
        if (dup >= 0) {
            if (WiFi.RSSI(i) > WiFi.RSSI(order[dup])) order[dup] = i;
        } else if (count < MAX_NETWORKS) {
            order[count++] = i;
        }
    }
    for (uint8_t a = 1; a < count; a++) {
        uint8_t v = order[a];
        int8_t b = a - 1;
        while (b >= 0 && WiFi.RSSI(order[b]) < WiFi.RSSI(v)) {
            order[b + 1] = order[b];
            b--;
        }
        order[b + 1] = v;
    }

    DynamicJsonDocument doc(JSON_ARRAY_SIZE(MAX_NETWORKS) +
                            MAX_NETWORKS * (JSON_OBJECT_SIZE(3) + 40) + 64);
    JsonArray nets = doc.createNestedArray("networks");
    for (uint8_t j = 0; j < count; j++) {
        JsonObject o = nets.createNestedObject();
        o["ssid"] = WiFi.SSID(order[j]);
        o["rssi"] = WiFi.RSSI(order[j]);
        o["secure"] = WiFi.encryptionType(order[j]) != ENC_TYPE_NONE;
    }
    String out;
    serializeJson(doc, out);
    _sendJson(200, out);
}

void SetupPortal::_handleConnect() {
    _lastActivity = millis();
    String ssid = _server.arg("ssid");
    String pass = _server.arg("pass");

    if (ssid.length() == 0 || ssid.length() > 32) {
        _sendJson(400, F("{\"ok\":false,\"error\":\"Enter the network name.\"}"));
        return;
    }
    if (pass.length() > 64 || (pass.length() > 0 && pass.length() < 8)) {
        _sendJson(400, F("{\"ok\":false,\"error\":\"WiFi passwords have 8 to 64 characters.\"}"));
        return;
    }
    if (_state == CONNECTING || _state == CONNECTED) {
        _sendJson(409, F("{\"ok\":false,\"error\":\"Already connecting. Give it a moment.\"}"));
        return;
    }

    _ssid = ssid;
    _pass = pass;
    _state = CONNECTING;
    _stateSince = millis();
    // WiFi.begin() can move the AP to the router's channel and cut this
    // response off, so reply first and start the attempt from the main loop.
    _beginPending = true;
    _sendJson(200, F("{\"ok\":true}"));
}

void SetupPortal::_handleNotFound() {
    // Every OS connectivity probe (/generate_204, /hotspot-detect.html,
    // /connecttest.txt, …) gets bounced to the setup page.
    _server.sendHeader(F("Location"),
                       String(F("http://")) + WiFi.softAPIP().toString() + '/');
    _server.sendHeader(F("Cache-Control"), F("no-store"));
    _server.send(302, F("text/plain"), "");
}
