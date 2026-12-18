/*
 * heartbeat.cpp
 * Implementation of heartbeat system
 */

#include "heartbeat.h"
#include <time.h>
#include <sensor_core.h>
#include "wifi_stability.h"  // WIFI_IS_CONNECTED

HeartbeatManager::HeartbeatManager()
    : heartbeatInterval(HEARTBEAT_INTERVAL_MS),
      lastHeartbeatTime(0),
      heartbeatCount(0),
      failedCount(0) {
}

void HeartbeatManager::begin(const String& devId, unsigned long interval) {
    deviceId = devId;
    heartbeatInterval = interval;
    lastHeartbeatTime = millis();
    
    Serial.printf("[Heartbeat] Initialized (interval: %lu ms)\n", heartbeatInterval);
}

void HeartbeatManager::loop() {
    #if !ENABLE_HEARTBEAT
    return;
    #endif
    
    // Only send if interval has elapsed
    if (millis() - lastHeartbeatTime < heartbeatInterval) {
        return;
    }
    
    // Only send if WiFi connected (don't queue heartbeats). Same test as the
    // readings use, so a board that needs the IP fallback still shows as online.
    if (!(WIFI_IS_CONNECTED())) {
        return;
    }
    
    sendHeartbeat();
}

bool HeartbeatManager::sendNow() {
    if (!(WIFI_IS_CONNECTED())) {
        return false;
    }
    
    return sendHeartbeat();
}

String HeartbeatManager::buildLineProtocol() {
    // sensor_heartbeat,device_id=X,location=Y uptime=N,free_heap=M,rssi=R,heartbeat_count=C,fw_version="V" [timestamp]
    // The timestamp is left off until NTP has synced, so InfluxDB stamps the
    // point on arrival instead of filing it under 1970.
    uint32_t now = (uint32_t)time(nullptr);

    char line[core::LINE_BUFFER_SIZE];
    core::formatHeartbeatLine(line, sizeof(line),
                              deviceId.c_str(), DEVICE_LOCATION,
                              millis() / 1000, ESP.getFreeHeap(), WiFi.RSSI(),
                              heartbeatCount + 1, FIRMWARE_VERSION_FULL,
                              core::isValidEpoch(now) ? now : 0);
    return String(line);
}

bool HeartbeatManager::sendHeartbeat() {
    #if !USE_REMOTE_DB
    return false;
    #endif
    
    String payload = buildLineProtocol();
    if (payload.length() == 0) {
        return false;  // no device id yet
    }
    
    // Build URL
    String url = String(DB_SERVER_URL);
    url += "?org=" + String(INFLUX_ORG);
    url += "&bucket=" + String(INFLUX_BUCKET);
    url += "&precision=s";
    
    http.setTimeout(3000);  // Shorter timeout for heartbeat
    http.begin(wifiClient, url);
    http.addHeader("Content-Type", "text/plain; charset=utf-8");
    http.addHeader("Authorization", "Token " + String(INFLUX_TOKEN));
    
    int httpCode = http.POST(payload);
    http.end();
    
    if (httpCode == 204 || httpCode == 200) {
        heartbeatCount++;
        lastHeartbeatTime = millis();
        
        // Only log every 10th heartbeat to avoid serial spam
        if (heartbeatCount % 10 == 0) {
            Serial.printf("[Heartbeat] ✓ Sent #%d (uptime: %lu min)\n", 
                          heartbeatCount, (millis() / 60000));
        }
        
        return true;
    } else {
        failedCount++;
        lastHeartbeatTime = millis();  // Update time even on failure to prevent spam
        
        if (httpCode > 0) {
            Serial.printf("[Heartbeat] ✗ Failed (HTTP %d)\n", httpCode);
        } else {
            Serial.printf("[Heartbeat] ✗ Failed (error: %s)\n", 
                          http.errorToString(httpCode).c_str());
        }
        
        return false;
    }
}
