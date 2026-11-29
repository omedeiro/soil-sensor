/*
 * wifi_manager.h
 * WiFi connection management with captive-portal provisioning
 */

#ifndef WIFI_MANAGER_WRAPPER_H
#define WIFI_MANAGER_WRAPPER_H

#include <Arduino.h>
#include <ESP8266WiFi.h>
#include "config.h"

class WifiConnection {
public:
    WifiConnection();

    /// Attempt to connect. With no hardcoded or saved credentials, open the
    /// setup portal (wifi_portal.h).
    bool connect();

    /// Returns true when the station is connected to an AP.
    bool isConnected();

    /// Return the local IP as a String.
    String localIP();

    /// Reset saved credentials (useful for a "factory reset" button).
    void resetSettings();
};

#endif // WIFI_MANAGER_WRAPPER_H
