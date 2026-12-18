/*
 * sensor_core.cpp
 * See sensor_core.h. No Arduino dependencies.
 */

#include "sensor_core.h"

#include <math.h>
#include <stdarg.h>
#include <stdio.h>

namespace core {

uint32_t resolveTimestamp(uint32_t capturedEpoch, uint32_t capturedMs,
                          uint32_t nowEpoch, uint32_t nowMs) {
    if (isValidEpoch(capturedEpoch)) {
        return capturedEpoch;
    }
    if (!isValidEpoch(nowEpoch)) {
        return 0;
    }
    // Unsigned subtraction stays correct across the 49.7-day millis() wrap.
    uint32_t ageSeconds = (uint32_t)(nowMs - capturedMs) / 1000UL;
    return nowEpoch - ageSeconds;
}

float moisturePercent(int raw, int airValue, int waterValue) {
    if (airValue == waterValue) {
        return NAN;
    }
    float pct = (float)(airValue - raw) / (float)(airValue - waterValue) * 100.0f;
    if (pct < 0.0f)   pct = 0.0f;
    if (pct > 100.0f) pct = 100.0f;
    return pct;
}

size_t escapeTag(char* out, size_t cap, const char* in) {
    if (!out || !in || cap == 0) return 0;
    size_t n = 0;
    for (const char* p = in; *p; p++) {
        bool needsEscape = (*p == ',' || *p == ' ' || *p == '=');
        if (n + (needsEscape ? 2 : 1) >= cap) {
            out[0] = '\0';
            return 0;
        }
        if (needsEscape) out[n++] = '\\';
        out[n++] = *p;
    }
    out[n] = '\0';
    return n;
}

namespace {

// Appends to a fixed buffer and remembers if anything ever failed to fit, so
// callers can build a line in several steps and check once at the end.
struct LineWriter {
    char*  out;
    size_t cap;
    size_t len;
    bool   ok;

    LineWriter(char* o, size_t c) : out(o), cap(c), len(0), ok(o && c > 0) {
        if (ok) out[0] = '\0';
    }

    void append(const char* fmt, ...) __attribute__((format(printf, 2, 3))) {
        if (!ok) return;
        va_list args;
        va_start(args, fmt);
        int n = vsnprintf(out + len, cap - len, fmt, args);
        va_end(args);
        if (n < 0 || (size_t)n >= cap - len) {
            ok = false;
            return;
        }
        len += (size_t)n;
    }

    void appendTag(const char* key, const char* value) {
        if (!ok || !value || !*value) return;
        char escaped[64];
        if (escapeTag(escaped, sizeof(escaped), value) == 0) {
            ok = false;
            return;
        }
        append(",%s=%s", key, escaped);
    }

    size_t finish(uint32_t epoch) {
        if (epoch != 0) append(" %lu", (unsigned long)epoch);
        if (!ok) {
            if (out && cap > 0) out[0] = '\0';
            return 0;
        }
        return len;
    }
};

bool hasText(const char* s) { return s && *s; }

}  // namespace

size_t formatReadingLine(char* out, size_t cap,
                         const char* deviceId, const char* location,
                         const Reading& r, uint32_t epoch) {
    LineWriter w(out, cap);
    if (!hasText(deviceId)) w.ok = false;

    w.append("%s", r.isClimate ? "climate_reading" : "sensor_reading");
    w.appendTag("device_id", deviceId);
    w.appendTag("location", location);
    w.append(" ");

    // Integers carry an 'i' suffix; floats do not.
    if (r.isClimate) {
        if (!isfinite(r.temperatureC) || !isfinite(r.humidity)) w.ok = false;
        w.append("temperature_c=%.2f,temperature_f=%.2f,humidity=%.2f,",
                 (double)r.temperatureC,
                 (double)celsiusToFahrenheit(r.temperatureC),
                 (double)r.humidity);
    } else {
        // A reading with unusable calibration still reports its raw value.
        if (isfinite(r.moisture)) w.append("moisture=%.1f,", (double)r.moisture);
        w.append("raw_adc=%di,", (int)r.raw);
    }
    w.append("uptime=%lui,", (unsigned long)r.uptime);
    if (!r.isClimate) w.append("crashes=%ui,", (unsigned)r.crashes);
    w.append("rssi=%di,free_heap=%lui", (int)r.rssi, (unsigned long)r.freeHeap);

    return w.finish(epoch);
}

size_t formatHeartbeatLine(char* out, size_t cap,
                           const char* deviceId, const char* location,
                           uint32_t uptime, uint32_t freeHeap, int rssi,
                           uint32_t heartbeatCount, const char* fwVersion,
                           uint32_t epoch) {
    LineWriter w(out, cap);
    if (!hasText(deviceId)) w.ok = false;

    w.append("sensor_heartbeat");
    w.appendTag("device_id", deviceId);
    w.appendTag("location", location);
    w.append(" uptime=%lui,free_heap=%lui,rssi=%di,heartbeat_count=%lui",
             (unsigned long)uptime, (unsigned long)freeHeap, rssi,
             (unsigned long)heartbeatCount);

    if (hasText(fwVersion)) {
        // String field: quotes and backslashes would need escaping, so a
        // version containing either is left out instead of breaking the line.
        bool clean = true;
        for (const char* p = fwVersion; *p; p++) {
            if (*p == '"' || *p == '\\' || *p == '\n') clean = false;
        }
        if (clean) w.append(",fw_version=\"%s\"", fwVersion);
    }

    return w.finish(epoch);
}

WriteResult classifyWrite(int httpCode) {
    if (httpCode == 204 || httpCode == 200) return WriteResult::Ok;
    if (httpCode == 400 || httpCode == 413 || httpCode == 422) return WriteResult::Rejected;
    return WriteResult::Retry;
}

}  // namespace core
