/*
 * Host-side unit tests for lib/sensor_core. Run with:  pio test -e native
 */

#include <math.h>
#include <stdio.h>
#include <string.h>

#include <string>
#include <vector>

#include <unity.h>

#include "sensor_core.h"

using namespace core;

void setUp() {}
void tearDown() {}

static const uint32_t T0 = 1797552000UL;  // some time in December 2026

static Reading soil(int raw, float moisture) {
    Reading r = {};
    r.epoch = T0;
    r.uptime = 600;
    r.freeHeap = 30000;
    r.rssi = -61;
    r.crashes = 2;
    r.isClimate = false;
    r.raw = (int16_t)raw;
    r.moisture = moisture;
    return r;
}

static Reading climate(float c, float h) {
    Reading r = {};
    r.epoch = T0;
    r.uptime = 600;
    r.freeHeap = 30000;
    r.rssi = -61;
    r.isClimate = true;
    r.temperatureC = c;
    r.humidity = h;
    return r;
}

// ─── Clock ───────────────────────────────────────────────────────────────────

void test_epoch_validity() {
    TEST_ASSERT_FALSE(isValidEpoch(0));
    TEST_ASSERT_FALSE(isValidEpoch(86400));  // a day after boot with no NTP
    TEST_ASSERT_FALSE(isValidEpoch(MIN_VALID_EPOCH - 1));
    TEST_ASSERT_TRUE(isValidEpoch(MIN_VALID_EPOCH));
    TEST_ASSERT_TRUE(isValidEpoch(T0));
}

void test_valid_capture_time_is_kept() {
    TEST_ASSERT_EQUAL_UINT32(T0, resolveTimestamp(T0, 5000, T0 + 900, 905000));
    // ...even if the clock is somehow invalid now.
    TEST_ASSERT_EQUAL_UINT32(T0, resolveTimestamp(T0, 5000, 12, 905000));
}

void test_unsynced_capture_is_backdated_by_age() {
    // Taken 10 minutes ago, before NTP had answered.
    TEST_ASSERT_EQUAL_UINT32(T0 - 600, resolveTimestamp(42, 100000, T0, 700000));
}

void test_backdating_survives_millis_wrap() {
    uint32_t before = 0xFFFFFFFFUL - 29999;  // 30 s before the wrap
    uint32_t after = 30000;                  // 30 s after it
    TEST_ASSERT_EQUAL_UINT32(T0 - 60, resolveTimestamp(0, before, T0, after));
}

void test_unknown_time_resolves_to_zero() {
    TEST_ASSERT_EQUAL_UINT32(0, resolveTimestamp(42, 100000, 642, 700000));
}

// ─── Calibration ─────────────────────────────────────────────────────────────

void test_moisture_scale() {
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 0.0f, moisturePercent(780, 780, 360));
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 100.0f, moisturePercent(360, 780, 360));
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 50.0f, moisturePercent(570, 780, 360));
}

void test_moisture_is_clamped() {
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 0.0f, moisturePercent(1023, 780, 360));
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 100.0f, moisturePercent(0, 780, 360));
}

void test_moisture_with_equal_calibration_is_nan_not_a_crash() {
    TEST_ASSERT_TRUE(isnan(moisturePercent(500, 600, 600)));
}

// ─── Line protocol ───────────────────────────────────────────────────────────

void test_soil_line_matches_schema() {
    char line[LINE_BUFFER_SIZE];
    size_t n = formatReadingLine(line, sizeof(line), "sensor-3", "living-room",
                                 soil(512, 63.84f), T0);
    TEST_ASSERT_EQUAL_STRING(
        "sensor_reading,device_id=sensor-3,location=living-room "
        "moisture=63.8,raw_adc=512i,uptime=600i,crashes=2i,rssi=-61i,free_heap=30000i "
        "1797552000",
        line);
    TEST_ASSERT_EQUAL_size_t(strlen(line), n);
}

void test_climate_line_matches_schema() {
    char line[LINE_BUFFER_SIZE];
    formatReadingLine(line, sizeof(line), "sensor-8", "living-room",
                      climate(21.5f, 44.25f), T0);
    TEST_ASSERT_EQUAL_STRING(
        "climate_reading,device_id=sensor-8,location=living-room "
        "temperature_c=21.50,temperature_f=70.70,humidity=44.25,"
        "uptime=600i,rssi=-61i,free_heap=30000i 1797552000",
        line);
}

void test_zero_epoch_omits_timestamp() {
    char line[LINE_BUFFER_SIZE];
    formatReadingLine(line, sizeof(line), "sensor-1", "bed-room", soil(500, 50.0f), 0);
    TEST_ASSERT_EQUAL_STRING(
        "sensor_reading,device_id=sensor-1,location=bed-room "
        "moisture=50.0,raw_adc=500i,uptime=600i,crashes=2i,rssi=-61i,free_heap=30000i",
        line);
}

void test_empty_device_id_is_refused() {
    char line[LINE_BUFFER_SIZE] = "stale";
    TEST_ASSERT_EQUAL_size_t(0, formatReadingLine(line, sizeof(line), "", "bed-room",
                                                  soil(500, 50.0f), T0));
    TEST_ASSERT_EQUAL_STRING("", line);
    TEST_ASSERT_EQUAL_size_t(0, formatHeartbeatLine(line, sizeof(line), nullptr, "bed-room",
                                                    1, 2, -3, 4, "2.5.0", T0));
}

void test_missing_location_drops_the_tag() {
    char line[LINE_BUFFER_SIZE];
    formatReadingLine(line, sizeof(line), "sensor-1", "", soil(500, 50.0f), 0);
    TEST_ASSERT_NOT_NULL(strstr(line, "sensor_reading,device_id=sensor-1 moisture="));
}

void test_tag_values_are_escaped() {
    char out[64];
    escapeTag(out, sizeof(out), "guest room,east=1");
    TEST_ASSERT_EQUAL_STRING("guest\\ room\\,east\\=1", out);

    char line[LINE_BUFFER_SIZE];
    formatReadingLine(line, sizeof(line), "sensor-1", "guest room", soil(500, 50.0f), 0);
    TEST_ASSERT_NOT_NULL(strstr(line, ",location=guest\\ room moisture="));
}

void test_nan_moisture_still_reports_raw() {
    char line[LINE_BUFFER_SIZE];
    size_t n = formatReadingLine(line, sizeof(line), "sensor-1", "bed-room",
                                 soil(500, NAN), T0);
    TEST_ASSERT_TRUE(n > 0);
    TEST_ASSERT_NULL(strstr(line, "moisture"));
    TEST_ASSERT_NULL(strstr(line, "nan"));
    TEST_ASSERT_NOT_NULL(strstr(line, " raw_adc=500i,"));
}

void test_nan_climate_reading_is_refused() {
    char line[LINE_BUFFER_SIZE];
    TEST_ASSERT_EQUAL_size_t(0, formatReadingLine(line, sizeof(line), "sensor-8", "x",
                                                  climate(NAN, 40.0f), T0));
}

void test_line_that_does_not_fit_is_refused_not_truncated() {
    char small[40] = "stale";
    TEST_ASSERT_EQUAL_size_t(0, formatReadingLine(small, sizeof(small), "sensor-1", "bed-room",
                                                  soil(500, 50.0f), T0));
    TEST_ASSERT_EQUAL_STRING("", small);
}

void test_heartbeat_line() {
    char line[LINE_BUFFER_SIZE];
    formatHeartbeatLine(line, sizeof(line), "sensor-5", "bed-room",
                        3600, 28000, -71, 60, "2.5.0+abc1234", T0);
    TEST_ASSERT_EQUAL_STRING(
        "sensor_heartbeat,device_id=sensor-5,location=bed-room "
        "uptime=3600i,free_heap=28000i,rssi=-71i,heartbeat_count=60i,"
        "fw_version=\"2.5.0+abc1234\" 1797552000",
        line);
}

void test_heartbeat_drops_unsafe_version_and_timestamp() {
    char line[LINE_BUFFER_SIZE];
    formatHeartbeatLine(line, sizeof(line), "sensor-5", "bed-room",
                        1, 2, -3, 4, "bad\"version", 0);
    TEST_ASSERT_EQUAL_STRING(
        "sensor_heartbeat,device_id=sensor-5,location=bed-room "
        "uptime=1i,free_heap=2i,rssi=-3i,heartbeat_count=4i",
        line);
}

// ─── Write results ───────────────────────────────────────────────────────────

void test_write_classification() {
    TEST_ASSERT_TRUE(classifyWrite(204) == WriteResult::Ok);
    TEST_ASSERT_TRUE(classifyWrite(200) == WriteResult::Ok);
    // The payload itself is bad: never send it again.
    TEST_ASSERT_TRUE(classifyWrite(400) == WriteResult::Rejected);
    TEST_ASSERT_TRUE(classifyWrite(413) == WriteResult::Rejected);
    TEST_ASSERT_TRUE(classifyWrite(422) == WriteResult::Rejected);
    // Server down, overloaded or misconfigured: keep the data.
    TEST_ASSERT_TRUE(classifyWrite(-1) == WriteResult::Retry);   // connection refused
    TEST_ASSERT_TRUE(classifyWrite(-11) == WriteResult::Retry);  // read timeout
    TEST_ASSERT_TRUE(classifyWrite(401) == WriteResult::Retry);  // token rotated
    TEST_ASSERT_TRUE(classifyWrite(404) == WriteResult::Retry);
    TEST_ASSERT_TRUE(classifyWrite(429) == WriteResult::Retry);
    TEST_ASSERT_TRUE(classifyWrite(500) == WriteResult::Retry);
    TEST_ASSERT_TRUE(classifyWrite(503) == WriteResult::Retry);
}

// ─── Offline queue ───────────────────────────────────────────────────────────

void test_ring_is_fifo() {
    ReadingRing<4> q;
    TEST_ASSERT_TRUE(q.isEmpty());
    for (int i = 0; i < 3; i++) TEST_ASSERT_TRUE(q.push(soil(100 + i, 0)));
    TEST_ASSERT_EQUAL_size_t(3, q.count());
    TEST_ASSERT_EQUAL_INT(100, q.at(0).raw);
    TEST_ASSERT_EQUAL_INT(102, q.at(2).raw);
}

void test_ring_keeps_readings_until_popped() {
    // The bug this replaces: the old drain removed a reading BEFORE sending it,
    // so every failed attempt threw one away. Looking must not remove.
    ReadingRing<4> q;
    q.push(soil(100, 0));
    q.push(soil(101, 0));
    for (int attempt = 0; attempt < 10; attempt++) {
        TEST_ASSERT_EQUAL_INT(100, q.at(0).raw);
    }
    TEST_ASSERT_EQUAL_size_t(2, q.count());

    q.pop(1);  // delivered
    TEST_ASSERT_EQUAL_size_t(1, q.count());
    TEST_ASSERT_EQUAL_INT(101, q.at(0).raw);
}

void test_ring_overwrites_oldest_when_full() {
    ReadingRing<3> q;
    for (int i = 0; i < 3; i++) TEST_ASSERT_TRUE(q.push(soil(i, 0)));
    TEST_ASSERT_FALSE(q.push(soil(3, 0)));
    TEST_ASSERT_FALSE(q.push(soil(4, 0)));
    TEST_ASSERT_EQUAL_size_t(3, q.count());
    TEST_ASSERT_EQUAL_UINT32(2, q.dropped());
    TEST_ASSERT_EQUAL_INT(2, q.at(0).raw);
    TEST_ASSERT_EQUAL_INT(4, q.at(2).raw);
}

void test_ring_pop_is_bounded_and_wraps() {
    ReadingRing<3> q;
    q.pop(5);  // nothing to remove
    TEST_ASSERT_TRUE(q.isEmpty());

    for (int round = 0; round < 5; round++) {
        q.push(soil(round * 10, 0));
        q.push(soil(round * 10 + 1, 0));
        TEST_ASSERT_EQUAL_INT(round * 10, q.at(0).raw);
        TEST_ASSERT_EQUAL_INT(round * 10 + 1, q.at(1).raw);
        q.pop(2);
        TEST_ASSERT_TRUE(q.isEmpty());
    }
    q.push(soil(7, 0));
    q.pop(99);
    TEST_ASSERT_TRUE(q.isEmpty());
}

// ─── Draining the queue ──────────────────────────────────────────────────────

// Stands in for InfluxDB: records every request body and answers as scripted.
struct FakeInflux {
    std::vector<std::string> requests;
    WriteResult answer = WriteResult::Ok;
    std::string poison;  // any request containing this is Rejected

    WriteResult operator()(const char* body) {
        requests.push_back(body);
        if (!poison.empty() && strstr(body, poison.c_str())) return WriteResult::Rejected;
        return answer;
    }
};

static int countLines(const std::string& body) {
    int n = body.empty() ? 0 : 1;
    for (char c : body) n += (c == '\n');
    return n;
}

static char drainBuf[4 * LINE_BUFFER_SIZE];

template <size_t N>
static DrainResult drain(ReadingRing<N>& q, FakeInflux& server, uint32_t nowEpoch = T0 + 3600,
                         size_t maxReadings = 12) {
    return drainRing(q, "sensor-3", "living-room", nowEpoch, 3600000, maxReadings,
                     drainBuf, sizeof(drainBuf),
                     [&server](const char* body) { return server(body); });
}

void test_drain_server_down_loses_nothing() {
    ReadingRing<8> q;
    for (int i = 0; i < 5; i++) q.push(soil(100 + i, 50));
    FakeInflux server;
    server.answer = WriteResult::Retry;

    // An outage lasting many read cycles: every attempt fails.
    for (int cycle = 0; cycle < 20; cycle++) {
        DrainResult d = drain(q, server);
        TEST_ASSERT_TRUE(d.stalled);
        TEST_ASSERT_EQUAL_INT(0, d.sent);
    }
    TEST_ASSERT_EQUAL_size_t(5, q.count());
    TEST_ASSERT_EQUAL_INT(100, q.at(0).raw);

    // Server back: everything arrives, in order, in one request.
    server.answer = WriteResult::Ok;
    server.requests.clear();
    DrainResult d = drain(q, server);
    TEST_ASSERT_EQUAL_INT(5, d.sent);
    TEST_ASSERT_FALSE(d.stalled);
    TEST_ASSERT_TRUE(q.isEmpty());
    TEST_ASSERT_EQUAL_size_t(1, server.requests.size());
    TEST_ASSERT_EQUAL_INT(5, countLines(server.requests[0]));
    TEST_ASSERT_TRUE(server.requests[0].find("raw_adc=100i") <
                     server.requests[0].find("raw_adc=104i"));
}

void test_drain_sends_at_most_max_readings_per_call() {
    ReadingRing<8> q;
    for (int i = 0; i < 7; i++) q.push(soil(100 + i, 50));
    FakeInflux server;

    DrainResult d = drain(q, server, T0 + 3600, 3);
    TEST_ASSERT_EQUAL_INT(3, d.sent);
    TEST_ASSERT_EQUAL_size_t(4, q.count());
    TEST_ASSERT_EQUAL_INT(103, q.at(0).raw);
}

void test_drain_respects_buffer_size() {
    ReadingRing<8> q;
    for (int i = 0; i < 6; i++) q.push(soil(100 + i, 50));
    FakeInflux server;
    char small[LINE_BUFFER_SIZE];  // fits two of these lines, not six

    DrainResult d = drainRing(q, "sensor-3", "living-room", T0, 0, 12, small, sizeof(small),
                              [&server](const char* body) { return server(body); });
    TEST_ASSERT_TRUE(d.sent >= 1 && d.sent < 6);
    TEST_ASSERT_EQUAL_INT(d.sent, countLines(server.requests[0]));
    TEST_ASSERT_EQUAL_size_t(6 - (size_t)d.sent, q.count());
    TEST_ASSERT_TRUE(strlen(small) < sizeof(small));
}

void test_drain_rejected_batch_discards_only_the_bad_line() {
    ReadingRing<8> q;
    for (int i = 0; i < 4; i++) q.push(soil(100 + i, 50));
    FakeInflux server;
    server.poison = "raw_adc=102i";

    DrainResult d = drain(q, server);
    TEST_ASSERT_EQUAL_INT(3, d.sent);
    TEST_ASSERT_EQUAL_INT(1, d.rejected);
    TEST_ASSERT_FALSE(d.stalled);
    TEST_ASSERT_TRUE(q.isEmpty());
    // One batch attempt, then one request per reading.
    TEST_ASSERT_EQUAL_size_t(5, server.requests.size());
}

void test_drain_single_rejected_reading_does_not_block_the_queue() {
    ReadingRing<8> q;
    q.push(soil(100, 50));
    FakeInflux server;
    server.answer = WriteResult::Rejected;

    DrainResult d = drain(q, server);
    TEST_ASSERT_EQUAL_INT(1, d.rejected);
    TEST_ASSERT_TRUE(q.isEmpty());
}

void test_drain_server_dying_mid_fallback_keeps_the_rest() {
    ReadingRing<8> q;
    for (int i = 0; i < 4; i++) q.push(soil(100 + i, 50));
    int calls = 0;
    // Batch is rejected, first single line is written, then the server goes away.
    auto post = [&calls](const char*) {
        calls++;
        if (calls == 1) return WriteResult::Rejected;
        if (calls == 2) return WriteResult::Ok;
        return WriteResult::Retry;
    };
    DrainResult d = drainRing(q, "sensor-3", "living-room", T0, 0, 12,
                              drainBuf, sizeof(drainBuf), post);
    TEST_ASSERT_EQUAL_INT(1, d.sent);
    TEST_ASSERT_TRUE(d.stalled);
    TEST_ASSERT_EQUAL_size_t(3, q.count());
    TEST_ASSERT_EQUAL_INT(101, q.at(0).raw);
}

void test_drain_waits_for_clock_then_backdates() {
    ReadingRing<8> q;
    Reading early = soil(100, 50);
    early.epoch = 37;           // NTP had not answered
    early.capturedMs = 600000;  // taken at 10 min of uptime
    q.push(early);
    FakeInflux server;

    // Clock still unknown: nothing is sent and nothing is lost.
    DrainResult d = drain(q, server, 3637);
    TEST_ASSERT_TRUE(d.waitingForClock);
    TEST_ASSERT_FALSE(d.stalled);
    TEST_ASSERT_EQUAL_size_t(0, server.requests.size());
    TEST_ASSERT_EQUAL_size_t(1, q.count());

    // Clock set (now = 60 min of uptime): written with its real time, 50 min ago.
    d = drain(q, server, T0);
    TEST_ASSERT_EQUAL_INT(1, d.sent);
    char expected[32];
    snprintf(expected, sizeof(expected), " %lu", (unsigned long)(T0 - 3000));
    TEST_ASSERT_NOT_NULL(strstr(server.requests[0].c_str(), expected));
}

void test_drain_drops_readings_no_line_can_be_built_for() {
    ReadingRing<8> q;
    q.push(climate(NAN, 40));  // would be refused by InfluxDB anyway
    q.push(climate(21, 40));
    FakeInflux server;

    DrainResult d = drain(q, server);
    TEST_ASSERT_EQUAL_INT(1, d.sent);
    TEST_ASSERT_EQUAL_INT(1, d.rejected);
    TEST_ASSERT_TRUE(q.isEmpty());
    TEST_ASSERT_EQUAL_INT(1, countLines(server.requests[0]));
}

void test_drain_empty_queue_sends_nothing() {
    ReadingRing<8> q;
    FakeInflux server;
    DrainResult d = drain(q, server);
    TEST_ASSERT_EQUAL_INT(0, d.sent);
    TEST_ASSERT_EQUAL_size_t(0, server.requests.size());
}

int main(int, char**) {
    UNITY_BEGIN();
    RUN_TEST(test_epoch_validity);
    RUN_TEST(test_valid_capture_time_is_kept);
    RUN_TEST(test_unsynced_capture_is_backdated_by_age);
    RUN_TEST(test_backdating_survives_millis_wrap);
    RUN_TEST(test_unknown_time_resolves_to_zero);
    RUN_TEST(test_moisture_scale);
    RUN_TEST(test_moisture_is_clamped);
    RUN_TEST(test_moisture_with_equal_calibration_is_nan_not_a_crash);
    RUN_TEST(test_soil_line_matches_schema);
    RUN_TEST(test_climate_line_matches_schema);
    RUN_TEST(test_zero_epoch_omits_timestamp);
    RUN_TEST(test_empty_device_id_is_refused);
    RUN_TEST(test_missing_location_drops_the_tag);
    RUN_TEST(test_tag_values_are_escaped);
    RUN_TEST(test_nan_moisture_still_reports_raw);
    RUN_TEST(test_nan_climate_reading_is_refused);
    RUN_TEST(test_line_that_does_not_fit_is_refused_not_truncated);
    RUN_TEST(test_heartbeat_line);
    RUN_TEST(test_heartbeat_drops_unsafe_version_and_timestamp);
    RUN_TEST(test_write_classification);
    RUN_TEST(test_ring_is_fifo);
    RUN_TEST(test_ring_keeps_readings_until_popped);
    RUN_TEST(test_ring_overwrites_oldest_when_full);
    RUN_TEST(test_ring_pop_is_bounded_and_wraps);
    RUN_TEST(test_drain_server_down_loses_nothing);
    RUN_TEST(test_drain_sends_at_most_max_readings_per_call);
    RUN_TEST(test_drain_respects_buffer_size);
    RUN_TEST(test_drain_rejected_batch_discards_only_the_bad_line);
    RUN_TEST(test_drain_single_rejected_reading_does_not_block_the_queue);
    RUN_TEST(test_drain_server_dying_mid_fallback_keeps_the_rest);
    RUN_TEST(test_drain_waits_for_clock_then_backdates);
    RUN_TEST(test_drain_drops_readings_no_line_can_be_built_for);
    RUN_TEST(test_drain_empty_queue_sends_nothing);
    return UNITY_END();
}
