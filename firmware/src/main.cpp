/*
 * main.cpp
 * ────────────────────────────────────────────────────────────────────
 * Soil Moisture Monitoring System — ESP8266 firmware (InfluxDB version)
 *
 * Flow:
 *   1. Init serial + sensor, set the device identity
 *   2. Connect to WiFi (hardcoded credentials, or the setup portal)
 *   3. Start NTP
 *   4. Once WiFi is up (at boot or any time later): OTA + HTTP server
 *   5. Loop: read sensor at configured interval, send to InfluxDB
 *
 * Nothing in setup() may depend on WiFi being up at that moment. A board that
 * boots before the router (power cut, router reboot) joins later from loop(),
 * and must end up in exactly the same state as one that joined at boot.
 * ────────────────────────────────────────────────────────────────────
 */

#include <Arduino.h>
#include <time.h>
#include <ArduinoOTA.h>
#include <ESP8266HTTPClient.h>
#include <WiFiClient.h>
#include "config.h"
#include "sensor.h"
#include "wifi_manager.h"
#include "wifi_stability.h"
#include "data_logger.h"
#include "web_server.h"

#if DEVICE_TYPE == DEVICE_TYPE_CLIMATE
#include "dht_sensor.h"
#endif

#include <sensor_core.h>

#if USE_REMOTE_DB
#include "database_client.h"
#endif

#if ENABLE_DIAGNOSTICS
#include "diagnostics.h"
#endif

#if ENABLE_HEARTBEAT
#include "heartbeat.h"
#endif

// ─── Global objects ──────────────────────────────────────────────────────────
SoilSensor          sensor;
#if DEVICE_TYPE == DEVICE_TYPE_CLIMATE
DHTSensor           dht;
#endif
WifiConnection      wifi;
WiFiStabilityManager wifiStability;
DataLogger          logger;
MonitorWebServer*   webServer = nullptr;

#if USE_REMOTE_DB
DatabaseClient  dbClient;
ReadingQueue    readingQueue;
#endif
String          deviceId;

#if ENABLE_DIAGNOSTICS
DiagnosticsManager diagnostics;
#endif

#if ENABLE_HEARTBEAT
HeartbeatManager heartbeat;
#endif

unsigned long lastReadTime = 0;
unsigned long bootTime = 0;
unsigned long lastHeapCheck = 0;
uint32_t      crashCount = 0;
uint32_t      totalReadings = 0;
bool          firstReadingTaken = false;
bool          networkServicesStarted = false;
bool          bootedFromCrash = false;
uint8_t       bootResetReason = 0;

// ─── NTP ─────────────────────────────────────────────────────────────────────
// Start SNTP. It keeps retrying in the background, so this is safe to call
// before WiFi is up; the clock becomes valid whenever a server first answers.
void startTimeSync() {
    configTime(UTC_OFFSET_SEC, UTC_OFFSET_DST_SEC, NTP_SERVER);
}

// Give NTP a few seconds to answer so the first reading carries a real
// timestamp. Not required: readings taken before the clock is set are sent
// without a timestamp (InfluxDB stamps them) or back-dated once it is.
void waitForTimeSync() {
    Serial.print(F("[NTP] Syncing time…"));
    time_t now = time(nullptr);
    int retries = 0;
    while (!core::isValidEpoch((uint32_t)now) && retries < 30) {
        delay(500);
        Serial.print('.');
        now = time(nullptr);
        retries++;
        yield();  // Feed watchdog
    }
    Serial.println();
    if (core::isValidEpoch((uint32_t)now)) {
        Serial.printf("[NTP] Time synced: %s", ctime(&now));
    } else {
        Serial.println(F("[NTP] No answer yet — will keep trying in the background"));
    }
}

// ─── Crash detection ─────────────────────────────────────────────────────────
void checkForCrash() {
    rst_info* resetInfo = ESP.getResetInfoPtr();
    bootResetReason = resetInfo->reason;

    Serial.println(F("─────────────────────────────────────"));
    Serial.println(F("📊 Boot Information:"));
    Serial.printf("  Reason: %s\n", ESP.getResetReason().c_str());
    Serial.printf("  Reset Info: %d\n", resetInfo->reason);

    // Reset reasons:
    // 0 = normal startup
    // 1 = hardware watchdog reset
    // 2 = exception reset
    // 3 = software watchdog reset
    // 4 = software restart
    // 5 = wake from deep sleep
    // 6 = external reset

    if (resetInfo->reason == REASON_WDT_RST ||
        resetInfo->reason == REASON_EXCEPTION_RST ||
        resetInfo->reason == REASON_SOFT_WDT_RST) {
        bootedFromCrash = true;
        crashCount++;
        Serial.printf("⚠️  CRASH DETECTED! Count: %u\n", crashCount);
        Serial.println(F("  This may indicate:"));
        Serial.println(F("    - Blocking code preventing watchdog feed"));
        Serial.println(F("    - Memory corruption"));
        Serial.println(F("    - Power supply issues"));
        // Reported to InfluxDB from startNetworkServices(), once WiFi is up.
    } else {
        Serial.println(F("✅ Clean boot"));
    }
    Serial.println(F("─────────────────────────────────────"));
}

// ─── WiFi Diagnostics (periodic) ─────────────────────────────────────────────
#if ENABLE_WIFI_DIAGNOSTICS
void logWiFiDiagnostics() {
    static unsigned long lastLog = 0;
    if (millis() - lastLog > 300000) {  // Every 5 minutes
        wifiStability.printDiagnostics();
        lastLog = millis();
    }
}
#endif

// ─── Network services ────────────────────────────────────────────────────────
// Everything that needs an IP address: OTA, the web page, and the boot report.
// Runs exactly once, the first time WiFi is up. That is in setup() when the
// router is there at boot, and from loop() when it only appears later.
//
// These used to be started from setup() only if WiFi happened to be connected
// at that instant. A board that booted during a router outage then joined the
// network minutes later with no OTA listener and no web server, and stayed
// that way until someone power-cycled it.
void startNetworkServices() {
    networkServicesStarted = true;

    // OTA updates
    ArduinoOTA.setHostname(deviceId.c_str());
    ArduinoOTA.setPassword(OTA_PASSWORD);

    ArduinoOTA.onStart([]() {
        String type = (ArduinoOTA.getCommand() == U_FLASH) ? "firmware" : "filesystem";
        Serial.println("[OTA] Update started: " + type);
    });

    ArduinoOTA.onEnd([]() {
        Serial.println("\n[OTA] Update complete! Rebooting...");
    });

    ArduinoOTA.onProgress([](unsigned int progress, unsigned int total) {
        Serial.printf("[OTA] Progress: %u%%\r", (progress / (total / 100)));
    });

    ArduinoOTA.onError([](ota_error_t error) {
        Serial.printf("[OTA] Error[%u]: ", error);
        if (error == OTA_AUTH_ERROR) Serial.println("Auth Failed");
        else if (error == OTA_BEGIN_ERROR) Serial.println("Begin Failed");
        else if (error == OTA_CONNECT_ERROR) Serial.println("Connect Failed");
        else if (error == OTA_RECEIVE_ERROR) Serial.println("Receive Failed");
        else if (error == OTA_END_ERROR) Serial.println("End Failed");
    });

    ArduinoOTA.begin();
    Serial.println(F("[OTA] Ready for wireless updates"));

    // Web server (optional - can disable to save memory)
    webServer = new MonitorWebServer(logger, sensor);
    webServer->begin();
    Serial.println(F("[HTTP] Local web server started (can disable to save memory)"));

    #if ENABLE_DIAGNOSTICS && USE_REMOTE_DB
    if (bootedFromCrash) {
        diagnostics.logCrashDetected(bootResetReason, ESP.getResetReason());
    }
    // Time from power-on to being online.
    diagnostics.logBootComplete(millis() - bootTime);
    #endif

    Serial.printf("[Net] Online after %lu s — IP %s\n",
                  (millis() - bootTime) / 1000, wifi.localIP().c_str());
}

// ─── Readings ────────────────────────────────────────────────────────────────
#if USE_REMOTE_DB
// Send a reading, or queue it if InfluxDB cannot be reached right now.
void deliverReading(const core::Reading& reading) {
    bool serverReachable = wifi.isConnected();

    // Oldest first: clear the backlog before sending the new reading.
    if (serverReachable && !readingQueue.isEmpty()) {
        DrainResult drained = dbClient.drainQueue(deviceId, readingQueue);
        if (drained.stalled) {
            // InfluxDB just failed to answer. Do not spend another three
            // attempts and timeouts on the new reading in the same pass.
            serverReachable = false;
        }
        yield();
    }

    core::WriteResult result = serverReachable
        ? dbClient.sendReading(deviceId, reading)
        : core::WriteResult::Retry;

    if (result != core::WriteResult::Retry) {
        return;  // delivered, or refused by InfluxDB and not worth keeping
    }

    Serial.println(F("[DB] Reading not delivered (WiFi down or server error)"));

    if (QUEUE_FAILED_READINGS) {
        if (readingQueue.push(reading)) {
            Serial.printf("[Queue] Reading queued (%u in queue)\n",
                          (unsigned)readingQueue.count());
        } else {
            Serial.println(F("[Queue] ✗ Queue full - oldest reading replaced"));
            #if ENABLE_DIAGNOSTICS
            diagnostics.logQueueOverflow(readingQueue.count());
            #endif
        }
    }
}
#endif

// Take one reading, log it and hand it to deliverReading().
void takeReading() {
    unsigned long readStart = millis();

    core::Reading reading = {};
    reading.epoch      = (uint32_t)time(nullptr);
    reading.capturedMs = millis();

#if DEVICE_TYPE == DEVICE_TYPE_CLIMATE
    ClimateReading c = dht.read();
    bool valid = c.valid;
    reading.isClimate    = true;
    reading.temperatureC = c.temperatureC;
    reading.humidity     = c.humidity;
#else
    SensorReading r = sensor.read();
    logger.addReading(r);
    bool valid = true;
    reading.isClimate = false;
    reading.raw       = (int16_t)r.rawValue;
    reading.moisture  = r.moisturePct;
#endif
    totalReadings++;

    reading.uptime   = (millis() - bootTime) / 1000;
    reading.freeHeap = ESP.getFreeHeap();
    reading.rssi     = (int16_t)WiFi.RSSI();
    reading.crashes  = (uint16_t)crashCount;

#if USE_REMOTE_DB
    if (valid) {
        deliverReading(reading);
    } else {
        Serial.println(F("[DHT] Skipping post - invalid reading (NaN)"));
    }
#endif

    // Log reading info to serial
    Serial.println(F("─────────────────────────────────────"));
    Serial.printf("[Sensor] Reading #%u\n", totalReadings);
#if DEVICE_TYPE == DEVICE_TYPE_CLIMATE
    Serial.printf("  Temperature: %.1f°F (%.1f°C)\n", c.temperatureF, c.temperatureC);
    Serial.printf("  Humidity: %.1f%%\n", c.humidity);
    Serial.printf("  Valid: %s\n", valid ? "yes" : "NO (NaN)");
#else
    Serial.printf("  Moisture: %.1f%%\n", r.moisturePct);
    Serial.printf("  Raw ADC: %d\n", r.rawValue);
    Serial.printf("  Logged: %zu readings\n", logger.count());
#endif
    Serial.printf("  Uptime: %lu s (%.1f min)\n",
                  (millis() - bootTime) / 1000,
                  (millis() - bootTime) / 60000.0);
    Serial.printf("  Free heap: %u bytes\n", ESP.getFreeHeap());
    Serial.printf("  WiFi RSSI: %d dBm\n", WiFi.RSSI());
    Serial.printf("  WiFi Status: %s\n", wifi.isConnected() ? "CONNECTED" : "DISCONNECTED");

#if USE_REMOTE_DB && QUEUE_FAILED_READINGS
    Serial.printf("  Queue size: %u / %u\n", (unsigned)readingQueue.count(), (unsigned)MAX_QUEUE_SIZE);
#endif

    Serial.printf("  Read duration: %lu ms\n", millis() - readStart);
    Serial.println(F("─────────────────────────────────────"));
    (void)valid;
}

// ─── setup() ─────────────────────────────────────────────────────────────────
void setup() {
    Serial.begin(SERIAL_BAUD);
    delay(200);
    Serial.println();
    Serial.println(F("═══════════════════════════════════════"));
    Serial.println(F("  🌱  Soil Moisture Monitoring System"));
    Serial.println(F("     Firmware " FIRMWARE_VERSION_FULL));
    Serial.print(F("  Device: "));
    Serial.print(F(DEVICE_ID));
    Serial.print(F("  ("));
    Serial.print(F(DEVICE_LOCATION));
    Serial.println(F(")"));
    Serial.print(F("  MAC:    "));
    Serial.println(WiFi.macAddress());
    Serial.println(F("═══════════════════════════════════════"));

    bootTime = millis();

    // Enable hardware watchdog
    #if ENABLE_HARDWARE_WATCHDOG
    ESP.wdtEnable(WDTO_8S);
    Serial.printf("[Watchdog] Hardware watchdog enabled (%d seconds)\n", WATCHDOG_TIMEOUT_SEC);
    #endif

    // Check for crashes
    checkForCrash();

    // 1. Sensor
    sensor.begin();
#if DEVICE_TYPE == DEVICE_TYPE_CLIMATE
    dht.begin();
#endif

    // 2. Identity. Comes from the build (or the MAC), never from the network,
    // so it is set before WiFi is even tried: every point this board writes is
    // tagged with it.
#if USE_REMOTE_DB
    deviceId = DatabaseClient::getDeviceId();
    Serial.printf("[DB] Device ID: %s\n", deviceId.c_str());
    Serial.printf("[DB] Location: %s\n", DEVICE_LOCATION);
    Serial.printf("[DB] InfluxDB URL: %s\n", DB_SERVER_URL);
    Serial.printf("[DB] Organization: %s\n", INFLUX_ORG);
    Serial.printf("[DB] Bucket: %s\n", INFLUX_BUCKET);

    #if ENABLE_DIAGNOSTICS
    diagnostics.begin(deviceId);
    #endif

    #if ENABLE_HEARTBEAT
    heartbeat.begin(deviceId, HEARTBEAT_INTERVAL_MS);
    #endif
#else
    deviceId = F(DEVICE_ID);
#endif

    // 3. WiFi
    if (!wifi.connect()) {
        Serial.println(F("[!] WiFi not available yet — stability manager will keep retrying"));
    }
    // Always initialize the WiFi stability manager so reconnection logic and
    // disconnect diagnostics work even when the router wasn't up at boot
    // (e.g. after a power outage).
    wifiStability.begin();

    // 4. NTP — started either way; it syncs whenever the network is there.
    startTimeSync();

    // 5. OTA + web server now if we are online, otherwise from loop() later.
    if (wifi.isConnected()) {
        waitForTimeSync();
        startNetworkServices();
    }

    Serial.println(F("═══════════════════════════════════════"));
    Serial.printf("Setup complete. Uptime: %lu s\n", (millis() - bootTime) / 1000);
    Serial.printf("Reading interval: %u min\n", (unsigned)(READ_INTERVAL_MS / 60000));
    Serial.printf("Remote DB: %s\n", USE_REMOTE_DB ? "enabled" : "disabled");
    Serial.printf("WiFi Diagnostics: %s\n", ENABLE_WIFI_DIAGNOSTICS ? "enabled" : "disabled");
    Serial.printf("Reading Queue: %s (%d max)\n", QUEUE_FAILED_READINGS ? "enabled" : "disabled", MAX_QUEUE_SIZE);
    Serial.printf("Diagnostics: %s\n", ENABLE_DIAGNOSTICS ? "enabled" : "disabled");
    Serial.printf("Heartbeat: %s (%lu s interval)\n", ENABLE_HEARTBEAT ? "enabled" : "disabled", (unsigned long)(HEARTBEAT_INTERVAL_MS / 1000));
    Serial.printf("Hardware Watchdog: %s\n", ENABLE_HARDWARE_WATCHDOG ? "enabled" : "disabled");
    Serial.printf("Free heap: %u bytes\n", ESP.getFreeHeap());
    Serial.println(F("═══════════════════════════════════════"));
}

// ─── loop() ──────────────────────────────────────────────────────────────────
void loop() {
    yield();  // Feed watchdog at start of loop

    #if ENABLE_HARDWARE_WATCHDOG
    ESP.wdtFeed();  // Explicitly feed hardware watchdog
    #endif

    // WiFi came up after setup() finished: start what setup() could not.
    if (!networkServicesStarted && wifi.isConnected()) {
        startNetworkServices();
    }

    // Handle OTA updates
    if (networkServicesStarted) {
        ArduinoOTA.handle();
        yield();
    }

    // Handle HTTP clients (if web server enabled)
    if (webServer) {
        webServer->handleClient();
        yield();
    }

    // WiFi stability monitoring and reconnection
    wifiStability.loop();
    yield();

    #if ENABLE_HEARTBEAT
    // Send heartbeat
    heartbeat.loop();
    yield();
    #endif

    #if ENABLE_DIAGNOSTICS
    // Check for low heap condition
    if (millis() - lastHeapCheck > 60000) {  // Check every minute
        int freeHeap = ESP.getFreeHeap();
        if (freeHeap < HEAP_LOW_THRESHOLD) {
            diagnostics.logHeapLowWarning(freeHeap, HEAP_LOW_THRESHOLD);
        }
        lastHeapCheck = millis();
    }
    #endif

#if ENABLE_WIFI_DIAGNOSTICS
    logWiFiDiagnostics();
#endif

    // Sensor reading: once straight after boot, then every READ_INTERVAL_MS.
    // Taken here and not in setup() so OTA is already being serviced by the
    // time the first read and POST run.
    if (!firstReadingTaken || millis() - lastReadTime >= READ_INTERVAL_MS) {
        takeReading();
        firstReadingTaken = true;
        lastReadTime = millis();
    }

    yield();  // Feed watchdog at end of loop
}
