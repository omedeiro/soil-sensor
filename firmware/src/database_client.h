/*
 * database_client.h
 * HTTP client for sending sensor readings to InfluxDB
 */

#ifndef DATABASE_CLIENT_H
#define DATABASE_CLIENT_H

#include <Arduino.h>
#include <ESP8266HTTPClient.h>
#include <WiFiClient.h>
#include <sensor_core.h>
#include "config.h"

// Readings that could not be delivered, oldest first. Held in RAM, so a reboot
// or power cut still loses them.
typedef core::ReadingRing<MAX_QUEUE_SIZE> ReadingQueue;

typedef core::DrainResult DrainResult;

class DatabaseClient {
public:
    DatabaseClient();

    /**
     * Send one reading to InfluxDB (up to 3 attempts).
     *
     * A reading taken before the clock was set is back-dated from the current
     * clock; if the clock is still unknown it is sent without a timestamp and
     * InfluxDB stamps it on arrival.
     *
     * @return Ok, Retry (queue it and try later) or Rejected (drop it).
     */
    core::WriteResult sendReading(const String& deviceId, const core::Reading& reading);

    /**
     * Send the oldest queued readings in a single request and remove them only
     * once InfluxDB has answered (core::drainRing). A reading is never removed
     * because of a network or server failure.
     *
     * Readings whose time is still unknown (taken before NTP synced, and the
     * clock is still not set) are left in place until it is.
     */
    DrainResult drainQueue(const String& deviceId, ReadingQueue& queue,
                           size_t maxReadings = MAX_DRAIN_PER_LOOP);

    /**
     * Get the device ID (either auto-generated from MAC or custom).
     * Does not need a WiFi connection.
     */
    static String getDeviceId();

private:
    WiFiClient wifiClient;
    HTTPClient http;

    /** MAC address as lowercase hex (e.g., "40915141d997"). */
    static String getMacAddress();

    /**
     * POST line protocol to InfluxDB. Retries only failures that can succeed
     * later; a payload InfluxDB rejects is not sent again.
     */
    core::WriteResult postToInflux(const char* payload, int maxAttempts);
};

#endif // DATABASE_CLIENT_H
