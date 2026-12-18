# Enhanced Logging and Monitoring System

This directory contains scripts and configuration for comprehensive system monitoring and boot reason tracking.

## Overview

The enhanced logging system tracks:
- **System boot reasons** (clean reboot, crash, power loss, filesystem corruption)
- **Service health** (InfluxDB, Grafana)
- **System resources** (disk, RAM, CPU temperature)
- **Grafana-specific failures** (detailed failure logs)
- **Reboot events** (with reasons and cooldown protection)

## Components

### 1. Startup Logger (`startup-logger.sh`)
**Purpose:** Runs once at boot to log why the system started

**Features:**
- Detects clean vs unclean shutdowns
- Identifies filesystem corruption (dirty bit)
- Logs kernel panics
- Records temperature at boot
- Checks USB drive mount status
- Verifies service status

**Log File:** `/mnt/sensor-data/logs/startup_history.log`

**Service:** `startup-logger.service` (oneshot at boot)

### 2. Health Monitor (removed)
`sensor-health-monitor` was removed in December 2026. It was a root service that restarted InfluxDB and Grafana and rebooted the Pi after three failed checks; it counted a full disk or a hot CPU as a failure and kept its 24 hour reboot cooldown in `/var/run`, which a reboot erases, so a full disk meant a reboot loop. Docker's restart policy restarts the containers. Sensor and database outages are reported to Slack by `sensor-health-check.timer` (`rpi-setup/install-health-timers.sh`). If it is still installed on the Pi, run `sudo rpi-setup/remove-legacy-monitors.sh --apply`.

### 3. Log Rotation (`logrotate.d/soil-sensor`)
**Purpose:** Prevent logs from consuming all disk space

**Rotation Schedule:**
- `health-monitor.log` - Daily, keep 7 days, max 100MB
- `startup_history.log` - Monthly, keep 12 months, max 10MB
- `metrics-collector.log` - Daily, keep 7 days, max 50MB
- `backup.log` - Weekly, keep 4 weeks, max 10MB

## Installation

### On your local machine:

```bash
cd /Users/owenmedeiros/soil-sensor/rpi-setup

# Copy files to Raspberry Pi
scp -r scripts systemd logrotate.d install-logging.sh omedeiro@10.128.198.28:~/rpi-setup/
```

### On the Raspberry Pi:

```bash
cd ~/rpi-setup
sudo ./install-logging.sh
```

The installer will:
1. Stop health monitor
2. Install startup logger
3. Update health monitor with enhanced logging
4. Configure log rotation
5. Rotate existing large logs
6. Test startup logger
7. Restart health monitor

## Viewing Logs

### Check startup history:
```bash
ssh omedeiro@10.128.198.28 "cat /mnt/sensor-data/logs/startup_history.log"
```

### Monitor health checks in real-time:
```bash
ssh omedeiro@10.128.198.28 "tail -f /mnt/sensor-data/logs/health-monitor.log"
```

### View Grafana failures:
```bash
ssh omedeiro@10.128.198.28 "cat /mnt/sensor-data/logs/grafana_failures.log"
```

### Check reboot reasons:
```bash
ssh omedeiro@10.128.198.28 "cat /mnt/sensor-data/logs/reboot_reasons.log"
```

### View last boot event:
```bash
ssh omedeiro@10.128.198.28 "tail -30 /mnt/sensor-data/logs/startup_history.log"
```

## Understanding Startup Log Entries

Example startup log entry:

```
================================================================
BOOT EVENT: 2026-05-18 19:00:00
----------------------------------------------------------------
Boot Time: May 18 19:00
System Uptime: 120s
Previous Boot: May 17 23:58
Boot Reason: UNCLEAN SHUTDOWN - Filesystem corruption detected
Details: Dirty bit is set. Fs was not properly unmounted
CPU Temperature at boot: 45°C
USB Drive: MOUNTED at /mnt/sensor-data
Service Status:
  ✓ InfluxDB: Active
  ✗ Grafana: Inactive
  ✓ Health Monitor: Active
================================================================
```

### Boot Reasons:

- **CLEAN REBOOT** - Normal `sudo reboot` command
- **CLEAN SHUTDOWN** - Normal `sudo shutdown` command
- **UNCLEAN SHUTDOWN** - Filesystem corruption detected (power loss, crash)
- **POWER EVENT** - Power-related issue
- **KERNEL PANIC** - Critical kernel error
- **UNKNOWN** - Unable to determine reason (likely crash/power loss)

## Troubleshooting

### Check if startup logger ran:
```bash
ssh omedeiro@10.128.198.28 "sudo journalctl -u startup-logger -n 50"
```

### Manually run startup logger:
```bash
ssh omedeiro@10.128.198.28 "sudo /usr/local/bin/startup-logger.sh"
```

### Check log rotation status:
```bash
ssh omedeiro@10.128.198.28 "sudo logrotate -d /etc/logrotate.d/soil-sensor"
```

### Large log file emergency rotation:
```bash
ssh omedeiro@10.128.198.28 "sudo logrotate -f /etc/logrotate.d/soil-sensor"
```

## What This Solved

**Problem:** Grafana was down for 18.5 hours (May 17 11:59 PM - May 18 6:31 PM) with no way to determine why.

**Root Cause:** 
- Raspberry Pi had unclean shutdown (power loss or crash)
- Filesystem corruption detected on USB drive
- Grafana failed to start after boot
- Health monitor was restarting Grafana but it never recovered
- No logs existed to track the boot reason

**Solution:**
1. **Startup logger** now captures every boot event and reason
2. **Enhanced health monitor** logs Grafana-specific failures
3. **Log rotation** prevents disk space issues from huge logs
4. **Reboot tracking** logs when/why automatic reboots occur

## Future Improvements

Consider adding:
1. **UPS monitoring** - If you add a UPS, integrate with NUT (Network UPS Tools)
2. **Email alerts** - Send emails on critical failures
3. **Grafana dashboard** - Visualize health monitor metrics
4. **Automatic log analysis** - Parse logs for common failure patterns
5. **Backup verification** - Verify backups complete successfully
