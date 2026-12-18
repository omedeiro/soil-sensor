/*
 * database_client.cpp
 * HTTP client for sending sensor readings to InfluxDB
 */

#include "database_client.h"
#include <ESP8266WiFi.h>
#include <time.h>

DatabaseClient::DatabaseClient() {}

String DatabaseClient::getMacAddress() {
    uint8_t mac[6];
    WiFi.macAddress(mac);
    
    char macStr[13];
    snprintf(macStr, sizeof(macStr), "%02x%02x%02x%02x%02x%02x",
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
    
    return String(macStr);
}

String DatabaseClient::getDeviceId() {
#if DEVICE_ID_AUTO
    // Auto-generate from MAC address
    String mac = getMacAddress();
    return "esp8266-" + mac;
#else
    // Use custom device ID from config
    String customId = String(DEVICE_ID);
    if (customId.length() > 0) {
        return customId;
    } else {
        // Fallback to MAC if custom ID is empty
        Serial.println(F("[DB] Warning: DEVICE_ID is empty, using MAC address"));
        String mac = getMacAddress();
        return "esp8266-" + mac;
    }
#endif
}

core::WriteResult DatabaseClient::postToInflux(const char* payload, int maxAttempts) {
    const int RETRY_DELAY_MS = 1000;

    // Build full URL with query parameters
    String url = String(DB_SERVER_URL);
    url += "?org=" + String(INFLUX_ORG);
    url += "&bucket=" + String(INFLUX_BUCKET);
    url += "&precision=s";

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
        http.setTimeout(5000);  // 5 second timeout
        http.begin(wifiClient, url);
        http.addHeader("Content-Type", "text/plain; charset=utf-8");
        http.addHeader("Authorization", "Token " + String(INFLUX_TOKEN));

        yield();  // Feed watchdog

        int httpCode = http.POST((const uint8_t*)payload, strlen(payload));
        core::WriteResult result = core::classifyWrite(httpCode);

        // InfluxDB returns 204 (No Content) on successful write
        if (result == core::WriteResult::Ok) {
            http.end();
            if (attempt > 1) {
                Serial.printf("[DB] ✓ Success on retry #%d (HTTP %d)\n", attempt, httpCode);
            }
            return result;
        }

        Serial.printf("[DB] Attempt %d/%d failed (HTTP %d)\n", attempt, maxAttempts, httpCode);
        if (httpCode > 0) {
            String response = http.getString();
            if (response.length() > 0 && response.length() < 200) {
                Serial.printf("[DB]   Error: %s\n", response.c_str());
            }
        } else {
            Serial.printf("[DB]   Error: %s\n", http.errorToString(httpCode).c_str());
        }
        http.end();

        // InfluxDB has refused this payload. Sending it again cannot work, so
        // do not spend the retries (or a queue slot) on it.
        if (result == core::WriteResult::Rejected) {
            Serial.println(F("[DB] ✗ Rejected by InfluxDB - not retrying"));
            return result;
        }

        if (attempt < maxAttempts) {
            delay(RETRY_DELAY_MS);
            yield();
        }
    }

    return core::WriteResult::Retry;
}

core::WriteResult DatabaseClient::sendReading(const String& deviceId,
                                              const core::Reading& reading) {
    uint32_t epoch = core::resolveTimestamp(reading.epoch, reading.capturedMs,
                                            (uint32_t)time(nullptr), millis());
    if (epoch == 0) {
        Serial.println(F("[DB] Clock not set yet - InfluxDB will timestamp this reading"));
    }

    char line[core::LINE_BUFFER_SIZE];
    if (core::formatReadingLine(line, sizeof(line), deviceId.c_str(), DEVICE_LOCATION,
                                reading, epoch) == 0) {
        Serial.println(F("[DB] ✗ Could not build a valid line for this reading - dropped"));
        return core::WriteResult::Rejected;
    }

    core::WriteResult result = postToInflux(line, 3);

    if (result == core::WriteResult::Ok) {
        if (reading.isClimate) {
            Serial.printf("[DB] ✓ Posted to InfluxDB: %s @ %.1f°C / %.1f%% RH\n",
                          deviceId.c_str(), reading.temperatureC, reading.humidity);
        } else {
            Serial.printf("[DB] ✓ Posted to InfluxDB: %s @ %.1f%%\n",
                          deviceId.c_str(), reading.moisture);
        }
    }

    return result;
}

DrainResult DatabaseClient::drainQueue(const String& deviceId, ReadingQueue& queue,
                                       size_t maxReadings) {
    if (queue.isEmpty()) {
        return DrainResult{0, 0, false, false};
    }

    unsigned long startTime = millis();

    Serial.println(F("─────────────────────────────────────"));
    Serial.printf("[Queue] Draining queue (%u readings)...\n", (unsigned)queue.count());

    // Room for a whole batch if the heap has it; otherwise one line at a time
    // from the stack, which is slower but still makes progress.
    char   single[core::LINE_BUFFER_SIZE];
    size_t cap = maxReadings * 160;
    char*  heapBuf = (cap > sizeof(single)) ? (char*)malloc(cap) : nullptr;
    char*  buf = heapBuf ? heapBuf : single;
    if (!heapBuf) cap = sizeof(single);

    DrainResult result = core::drainRing(
        queue, deviceId.c_str(), DEVICE_LOCATION,
        (uint32_t)time(nullptr), millis(), maxReadings, buf, cap,
        [this](const char* body) {
            yield();
            return postToInflux(body, 1);  // one attempt: do not block for long
        });

    free(heapBuf);

    if (result.waitingForClock) {
        Serial.println(F("[Queue] Waiting for the clock to be set before sending"));
    }
    Serial.printf("[Queue] Drain complete: %d sent, %d rejected, %u remaining%s (took %lu ms)\n",
                  result.sent, result.rejected, (unsigned)queue.count(),
                  result.stalled ? ", server unreachable" : "",
                  millis() - startTime);
    Serial.println(F("─────────────────────────────────────"));

    return result;
}
