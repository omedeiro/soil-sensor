/*
 * wifi_portal.h
 * Captive-portal WiFi provisioning: a soft-AP, a wildcard DNS server and a
 * single-page setup UI (portal_page.h). Replaces tzapu/WiFiManager.
 */

#ifndef WIFI_PORTAL_H
#define WIFI_PORTAL_H

#include <Arduino.h>
#include <ESP8266WiFi.h>
#include <ESP8266WebServer.h>
#include <DNSServer.h>

class SetupPortal {
public:
    SetupPortal();

    /// Open the setup network and block until the user's credentials get the
    /// station online (returns true) or nobody has touched the portal for
    /// `idleTimeoutSec` seconds (returns false). Credentials that connect are
    /// persisted to SDK flash, so later boots use them without the portal.
    bool run(const char* apName, const char* apPassword,
             unsigned long idleTimeoutSec);

private:
    enum State { IDLE, CONNECTING, CONNECTED, FAILED };

    ESP8266WebServer _server;
    DNSServer        _dns;

    State         _state;
    const char*   _reason;         // why the last attempt failed
    String        _ssid, _pass;    // credentials being tried
    bool          _beginPending;   // start the attempt after the HTTP reply is out
    bool          _successSeen;    // the page has been told we're connected
    unsigned long _stateSince;
    unsigned long _lastActivity;

    void _handleRoot();
    void _handleStatus();
    void _handleScan();
    void _handleConnect();
    void _handleNotFound();
    void _sendJson(int code, const String& body);
    void _pollConnection();
};

#endif // WIFI_PORTAL_H
