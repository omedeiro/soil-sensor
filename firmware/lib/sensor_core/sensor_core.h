/*
 * sensor_core.h
 * Hardware-independent logic for the sensor firmware: clock validation,
 * calibration maths, InfluxDB line protocol, write-result classification and
 * the offline reading queue.
 *
 * Nothing in here may include Arduino.h. That is what lets `pio test -e native`
 * compile and run it on a laptop or in CI (see firmware/test/).
 */

#ifndef SENSOR_CORE_H
#define SENSOR_CORE_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace core {

// ─── Clock ───────────────────────────────────────────────────────────────────
// time(nullptr) counts up from 0 until NTP answers, so anything before 2021
// means "the clock has never been set", not a real time.
const uint32_t MIN_VALID_EPOCH = 1609459200UL;  // 2021-01-01T00:00:00Z

inline bool isValidEpoch(uint32_t epoch) { return epoch >= MIN_VALID_EPOCH; }

/**
 * Work out the timestamp to write for a reading.
 *
 * @param capturedEpoch  time(nullptr) when the reading was taken (may be invalid)
 * @param capturedMs     millis() when the reading was taken
 * @param nowEpoch       time(nullptr) now (may be invalid)
 * @param nowMs          millis() now
 * @return the reading's epoch seconds, or 0 when it cannot be known yet.
 *
 * A reading taken with a valid clock keeps its own timestamp. One taken before
 * NTP synced is back-dated from the current clock by its age. If neither clock
 * is valid the answer is 0, and the caller decides (a live reading is sent
 * without a timestamp so InfluxDB stamps it; a queued one waits).
 */
uint32_t resolveTimestamp(uint32_t capturedEpoch, uint32_t capturedMs,
                          uint32_t nowEpoch, uint32_t nowMs);

// ─── Soil calibration ────────────────────────────────────────────────────────
/**
 * Map a raw ADC value to 0-100 % moisture (higher ADC = drier).
 * Returns NaN when air == water, where the scale is undefined, instead of
 * dividing by zero.
 */
float moisturePercent(int raw, int airValue, int waterValue);

// ─── Reading ─────────────────────────────────────────────────────────────────
// One soil or climate sample plus the device stats sent with it. Plain data so
// a few hours of them fit in RAM (see ReadingRing).
struct Reading {
    uint32_t epoch;         // time(nullptr) at capture; invalid if NTP had not synced
    uint32_t capturedMs;    // millis() at capture
    uint32_t uptime;        // seconds
    uint32_t freeHeap;      // bytes
    int16_t  rssi;          // dBm
    uint16_t crashes;
    bool     isClimate;
    int16_t  raw;           // soil: raw ADC
    float    moisture;      // soil: percent, NaN if calibration is unusable
    float    temperatureC;  // climate
    float    humidity;      // climate: percent RH
};

inline float celsiusToFahrenheit(float c) { return c * 1.8f + 32.0f; }

// ─── InfluxDB line protocol ──────────────────────────────────────────────────
const size_t LINE_BUFFER_SIZE = 256;  // comfortably holds any single line built here

/**
 * Escape a tag value (commas, spaces and equals signs need a backslash).
 * @return bytes written excluding the terminator, or 0 if it did not fit.
 */
size_t escapeTag(char* out, size_t cap, const char* in);

/**
 * Build the line for a soil (`sensor_reading`) or climate (`climate_reading`)
 * sample. `epoch` 0 omits the timestamp so InfluxDB assigns the arrival time.
 * `location` may be empty or null to omit the tag.
 *
 * @return bytes written excluding the terminator, or 0 if the line could not
 *         be built (empty device id, a non-finite climate value, or no room).
 */
size_t formatReadingLine(char* out, size_t cap,
                         const char* deviceId, const char* location,
                         const Reading& r, uint32_t epoch);

/** Build the `sensor_heartbeat` line. Same return and `epoch` rules as above. */
size_t formatHeartbeatLine(char* out, size_t cap,
                           const char* deviceId, const char* location,
                           uint32_t uptime, uint32_t freeHeap, int rssi,
                           uint32_t heartbeatCount, const char* fwVersion,
                           uint32_t epoch);

// ─── Write results ───────────────────────────────────────────────────────────
enum class WriteResult : uint8_t {
    Ok,        // written
    Retry,     // could not be delivered now; the same request may work later
    Rejected,  // InfluxDB refused this payload; sending it again cannot work
};

/**
 * Classify the HTTP status of an InfluxDB write (or a negative HTTPClient
 * error). Only 400, 413 and 422 mean the payload itself is bad. Everything
 * else, including 401/403/404, is kept for retry: those are configuration
 * problems on one side or the other, and discarding data would not fix them.
 */
WriteResult classifyWrite(int httpCode);

// ─── Offline queue ───────────────────────────────────────────────────────────
// Fixed-size FIFO of readings that could not be delivered. When it is full the
// OLDEST reading is overwritten: after a long outage the recent history is
// worth more than the start of it.
template <size_t N>
class ReadingRing {
public:
    /** Add a reading. Returns false if that overwrote the oldest one. */
    bool push(const Reading& r) {
        _buf[(_tail + _count) % N] = r;
        if (_count < N) {
            _count++;
            return true;
        }
        _tail = (_tail + 1) % N;
        _dropped++;
        return false;
    }

    /** Oldest-first access without removing; index must be < count(). */
    const Reading& at(size_t index) const { return _buf[(_tail + index) % N]; }

    /** Remove the `n` oldest readings (after they were delivered). */
    void pop(size_t n) {
        if (n > _count) n = _count;
        _tail = (_tail + n) % N;
        _count -= n;
    }

    size_t   count() const    { return _count; }
    size_t   capacity() const { return N; }
    bool     isEmpty() const  { return _count == 0; }
    uint32_t dropped() const  { return _dropped; }  // total overwritten since boot

private:
    Reading  _buf[N];
    size_t   _tail = 0;    // index of the oldest reading
    size_t   _count = 0;
    uint32_t _dropped = 0;
};

struct DrainResult {
    int  sent;             // queued readings delivered and removed
    int  rejected;         // queued readings that can never be written; removed
    bool stalled;          // the server could not be reached; the rest stay queued
    bool waitingForClock;  // the oldest reading has no known time yet
};

/**
 * Send the oldest queued readings as one request and remove them only after
 * the server has answered. A reading is never removed because of a network or
 * server failure: that was the bug in the previous drain, which took each
 * reading out of the queue before trying to send it.
 *
 * @param nowEpoch,nowMs  the current clock, for back-dating readings taken
 *                        before NTP synced. Such readings wait (and block the
 *                        ones behind them) until the clock is valid.
 * @param maxReadings     most readings to cover in one call
 * @param buf,cap         scratch space for the request body; cap must be at
 *                        least LINE_BUFFER_SIZE. Fewer readings are sent per
 *                        call if it is too small for maxReadings.
 * @param post            callable (const char* body) -> WriteResult
 */
template <size_t N, typename PostFn>
DrainResult drainRing(ReadingRing<N>& queue,
                      const char* deviceId, const char* location,
                      uint32_t nowEpoch, uint32_t nowMs, size_t maxReadings,
                      char* buf, size_t cap, PostFn post) {
    DrainResult result = {0, 0, false, false};
    if (queue.isEmpty() || !buf || cap < LINE_BUFFER_SIZE) {
        return result;
    }

    char line[LINE_BUFFER_SIZE];
    size_t taken = 0;      // readings covered by this request
    size_t len = 0;        // bytes of body built so far
    int lines = 0;         // readings that produced a line
    int unwritable = 0;    // readings no line could be built for
    buf[0] = '\0';

    while (taken < queue.count() && taken < maxReadings) {
        const Reading& r = queue.at(taken);
        uint32_t epoch = resolveTimestamp(r.epoch, r.capturedMs, nowEpoch, nowMs);
        if (epoch == 0) {
            // Writing it now would stamp an old reading with the current time.
            if (taken == 0) result.waitingForClock = true;
            break;
        }
        size_t n = formatReadingLine(line, sizeof(line), deviceId, location, r, epoch);
        if (n == 0) {
            unwritable++;
        } else {
            size_t separator = (lines > 0) ? 1 : 0;
            if (len + separator + n + 1 > cap) break;  // send what fits
            if (separator) buf[len++] = '\n';
            memcpy(buf + len, line, n + 1);
            len += n;
            lines++;
        }
        taken++;
    }

    if (taken == 0) {
        return result;
    }

    WriteResult outcome = (lines > 0) ? post((const char*)buf) : WriteResult::Ok;

    if (outcome == WriteResult::Ok) {
        queue.pop(taken);
        result.sent = lines;
        result.rejected = unwritable;
    } else if (outcome == WriteResult::Retry) {
        result.stalled = true;
    } else if (lines == 1) {
        queue.pop(taken);
        result.rejected = 1 + unwritable;
    } else {
        // InfluxDB refuses a whole request over one bad line. Go one reading at
        // a time so only the line really at fault is discarded.
        for (size_t i = 0; i < taken; i++) {
            const Reading& r = queue.at(0);
            uint32_t epoch = resolveTimestamp(r.epoch, r.capturedMs, nowEpoch, nowMs);
            WriteResult single = WriteResult::Rejected;
            if (epoch != 0 &&
                formatReadingLine(line, sizeof(line), deviceId, location, r, epoch) > 0) {
                single = post((const char*)line);
            }
            if (single == WriteResult::Retry) {
                result.stalled = true;
                break;
            }
            if (single == WriteResult::Ok) result.sent++;
            else result.rejected++;
            queue.pop(1);
        }
    }

    return result;
}

}  // namespace core

#endif  // SENSOR_CORE_H
