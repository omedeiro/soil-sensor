# Raspberry Pi Recovery Guide

**Disaster recovery procedures for the Soil Moisture Monitoring System**

This guide documents the complete rebuild process when the Raspberry Pi 5 experiences catastrophic failure (SD card corruption, filesystem damage, hardware replacement, etc.).

---

## Table of Contents

1. [When to Use This Guide](#when-to-use-this-guide)
2. [Prerequisites](#prerequisites)
3. [Recovery Process](#recovery-process)
4. [Troubleshooting](#troubleshooting)
5. [Differences from Standard Installation](#differences-from-standard-installation)
6. [Post-Recovery Checklist](#post-recovery-checklist)
7. [Backup and Restore Procedures](#backup-and-restore-procedures)

---

## When to Use This Guide

Use this recovery guide when:

- **SD card corruption** after improper shutdown or power loss
- **Filesystem corruption** preventing normal boot
- **Fresh Raspberry Pi installation** needed (new SD card, new hardware, etc.)
- **Docker-based installation required** (APT package installation fails)
- **Standard `install.sh` fails** due to distribution-specific issues

**This guide uses Docker containers instead of native APT packages** due to compatibility issues with Debian Trixie (GPG key verification failures).

---

## Prerequisites

### Hardware Required

- Raspberry Pi 5 (or compatible model)
- 256GB USB drive (labeled "sensor-data", formatted as ext4)
- MicroSD card (32GB+ recommended)
- Computer with SD card reader
- Network connection (Ethernet or WiFi)

### Software Required

- [Raspberry Pi Imager](https://www.raspberrypi.com/software/) (for SD card preparation)
- SSH client (Terminal on macOS/Linux, PuTTY on Windows)
- Git (for cloning repository)

### Information Needed

- **WiFi credentials** (if not using Ethernet)
- **Cloudflare account** (for public dashboard access)
- **Cloudflare Tunnel token** (if restoring existing tunnel)
- **InfluxDB credentials** (if restoring from backup)

---

## Recovery Process

### Step 1: Prepare Fresh SD Card

1. **Download Raspberry Pi OS:**
   - Open Raspberry Pi Imager
   - Choose: **Raspberry Pi OS (64-bit)** (Debian Bookworm or Trixie)

2. **Configure OS settings** (click gear icon):
   ```
   Hostname: raspberrypi (or custom)
   Username: omedeiro
   Password: <your-password>
   WiFi SSID: <your-network>
   WiFi Password: <your-password>
   Locale: <your-timezone>
   Enable SSH: ✓ (password authentication)
   ```

3. **Flash SD card:**
   - Select storage device
   - Click "Write"
   - Wait for completion (~5-10 minutes)

4. **Boot Raspberry Pi:**
   - Insert SD card into Pi
   - Connect power
   - Wait 2-3 minutes for first boot
   - Find IP address: `ping raspberrypi.local` or check router

### Step 2: Fix Corrupted System Files (If Needed)

**Only required if recovering from improper shutdown/filesystem corruption.**

1. **SSH into Pi:**
   ```bash
   ssh omedeiro@10.128.198.28  # Replace with your Pi's IP
   ```

2. **Check for corrupted config files:**
   ```bash
   # Check initramfs config files
   ls -la /etc/initramfs-tools/
   cat /etc/initramfs-tools/update-initramfs.conf
   cat /etc/initramfs-tools/initramfs.conf
   ```

3. **Fix corrupted files if needed:**
   ```bash
   # Restore default update-initramfs.conf
   echo "update_initramfs=yes" | sudo tee /etc/initramfs-tools/update-initramfs.conf
   
   # Restore default initramfs.conf
   sudo tee /etc/initramfs-tools/initramfs.conf > /dev/null <<EOF
   MODULES=most
   BUSYBOX=auto
   KEYMAP=n
   COMPRESS=zstd
   DEVICE=
   NFSROOT=auto
   RUNSIZE=10%
   EOF
   
   # Rebuild initramfs
   sudo update-initramfs -u
   ```

### Step 3: Mount USB Drive

1. **Identify USB drive:**
   ```bash
   lsblk
   # Look for 256GB device (usually /dev/sda1)
   ```

2. **Check filesystem (if recovering from corruption):**
   ```bash
   sudo umount /dev/sda1  # If already mounted
   sudo fsck.ext4 -y /dev/sda1  # Auto-repair filesystem
   ```

3. **Create mount point and mount:**
   ```bash
   sudo mkdir -p /mnt/sensor-data
   sudo mount /dev/sda1 /mnt/sensor-data
   
   # Verify mount
   df -h | grep sensor-data
   ```

4. **Configure auto-mount at boot:**
   ```bash
   # Get UUID
   UUID=$(sudo blkid -s UUID -o value /dev/sda1)
   
   # Add to /etc/fstab
   echo "UUID=$UUID /mnt/sensor-data ext4 defaults,nofail 0 2" | sudo tee -a /etc/fstab
   
   # Test fstab
   sudo mount -a
   ```

### Step 4: Install Docker

**Why Docker?** Native APT packages fail on Debian Trixie due to GPG key verification issues with InfluxData and Grafana repositories.

1. **Install Docker:**
   ```bash
   curl -fsSL https://get.docker.com -o get-docker.sh
   sudo sh get-docker.sh
   sudo usermod -aG docker $USER
   
   # Logout and login for group changes
   exit
   ssh omedeiro@10.128.198.28
   
   # Verify Docker
   docker --version
   docker ps
   ```

### Step 5: Install InfluxDB (Docker)

1. **Create data directory:**
   ```bash
   sudo mkdir -p /mnt/sensor-data/influxdb/data
   sudo mkdir -p /mnt/sensor-data/influxdb/config
   sudo chown -R $USER:$USER /mnt/sensor-data/influxdb
   ```

2. **Run InfluxDB container:**
   ```bash
   docker run -d \
     --name influxdb \
     --restart always \
     -p 8086:8086 \
     -v /mnt/sensor-data/influxdb/data:/var/lib/influxdb2 \
     -v /mnt/sensor-data/influxdb/config:/etc/influxdb2 \
     -e DOCKER_INFLUXDB_INIT_MODE=setup \
     -e DOCKER_INFLUXDB_INIT_USERNAME=admin \
     -e DOCKER_INFLUXDB_INIT_PASSWORD=CHOOSE_A_NEW_PASSWORD \
     -e DOCKER_INFLUXDB_INIT_ORG=soil-monitoring \
     -e DOCKER_INFLUXDB_INIT_BUCKET=sensor-readings \
     -e DOCKER_INFLUXDB_INIT_RETENTION=365d \
     -e DOCKER_INFLUXDB_INIT_ADMIN_TOKEN=YOUR_ADMIN_TOKEN_HERE \
     influxdb:2.7.12
   ```

3. **Verify InfluxDB:**
   ```bash
   # Check container status
   docker ps | grep influxdb
   
   # Check health
   curl http://localhost:8086/health
   
   # Expected output: {"status":"pass"}
   ```

4. **Access InfluxDB UI:**
   - Open browser: `http://10.128.198.28:8086`
   - Login: admin / the password you chose in step 2
   - Create tokens:
     - **Write token** for ESP8266 sensors (write access to sensor-readings bucket)
     - **Read token** for Grafana (read access to sensor-readings bucket)

### Step 6: Install Grafana (Docker)

1. **Create data directory:**
   ```bash
   sudo mkdir -p /mnt/sensor-data/grafana/data
   sudo mkdir -p /mnt/sensor-data/grafana/logs
   sudo mkdir -p /mnt/sensor-data/grafana/plugins
   
   # Grafana runs as user 472 in container
   sudo chown -R 472:472 /mnt/sensor-data/grafana
   ```

2. **Run Grafana container:**
   ```bash
   docker run -d \
     --name grafana \
     --restart always \
     -p 3000:3000 \
     -v /mnt/sensor-data/grafana/data:/var/lib/grafana \
     -v /mnt/sensor-data/grafana/logs:/var/log/grafana \
     -v /mnt/sensor-data/grafana/plugins:/var/lib/grafana/plugins \
     -e GF_AUTH_ANONYMOUS_ENABLED=true \
     -e GF_AUTH_ANONYMOUS_ORG_ROLE=Viewer \
     -e GF_SECURITY_ALLOW_EMBEDDING=true \
     grafana/grafana:latest
   ```

3. **Verify Grafana:**
   ```bash
   # Check container status
   docker ps | grep grafana
   
   # Check logs
   docker logs grafana --tail 50
   
   # Expected: "HTTP Server Listen" message
   ```

4. **Access Grafana UI:**
   - Open browser: `http://10.128.198.28:3000`
   - Login: `admin` with Grafana's factory password. It asks for a new one at first login: set one, then put it in `/mnt/sensor-data/config/panel-health.env` as `GRAFANA_PASSWORD=`
   - Anonymous viewing is enabled (no login required for dashboards)

### Step 7: Configure InfluxDB Data Source in Grafana

1. **Add InfluxDB data source:**
   - Grafana UI → Configuration (⚙️) → Data sources → Add data source
   - Select: **InfluxDB**

2. **Configure connection:**
   ```
   Name: InfluxDB-SoilMonitoring
   Query Language: Flux
   URL: http://localhost:8086
   Access: Server (default)
   
   InfluxDB Details:
   Organization: soil-monitoring
   Token: <YOUR_INFLUXDB_READ_TOKEN>
   Default Bucket: sensor-readings
   ```

3. **Save and test:**
   - Click "Save & test"
   - Expected: "✓ datasource is working. 1 buckets found"
   - **Note the datasource UID** (needed for dashboard imports)

### Step 8: Install Cloudflare Tunnel

**For public HTTPS access to Grafana dashboard.**

1. **Install cloudflared:**
   ```bash
   # Download cloudflared for ARM64
   wget https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64.deb
   sudo dpkg -i cloudflared-linux-arm64.deb
   
   # Verify installation
   cloudflared --version
   ```

2. **Option A: Create new tunnel (first-time setup):**
   ```bash
   # Login to Cloudflare
   cloudflared tunnel login
   # Opens browser for authentication
   
   # Create tunnel
   cloudflared tunnel create soil-sensor-grafana
   # Note the tunnel ID and credentials file location
   
   # Create config
   mkdir -p ~/.cloudflared
   cat > ~/.cloudflared/config.yml <<EOF
   tunnel: soil-sensor-grafana
   credentials-file: /home/omedeiro/.cloudflared/<TUNNEL_ID>.json
   
   ingress:
     - hostname: soil.owenmedeiros.com
       service: http://localhost:3000
     - service: http_status:404
   EOF
   
   # Route DNS
   cloudflared tunnel route dns soil-sensor-grafana soil.owenmedeiros.com
   ```

3. **Option B: Restore existing tunnel (recovery):**
   ```bash
   # Install tunnel as service using existing token
   sudo cloudflared service install <YOUR_TUNNEL_TOKEN>
   
   # Start service
   sudo systemctl start cloudflared
   sudo systemctl enable cloudflared
   
   # Verify status
   sudo systemctl status cloudflared
   cloudflared tunnel list
   ```

4. **Verify public access:**
   ```bash
   curl -I https://soil.owenmedeiros.com
   # Expected: HTTP/2 200
   ```

### Step 9: Deploy Grafana Dashboards

1. **Clone repository:**
   ```bash
   cd ~
   git clone https://github.com/omedeiro/soil-sensor.git
   cd soil-sensor/grafana-dashboards
   ```

2. **Update dashboard datasource UIDs:**
   ```bash
   # Get your datasource UID from Grafana
   # (Settings → Data sources → InfluxDB-SoilMonitoring → URL contains UID)
   
   # Update sensors-config.json
   vim sensors-config.json
   # Change "influxdb_datasource_uid" to your actual UID
   ```

3. **Deploy main dashboard:**
   ```bash
   # Validate configuration
   ./scripts/validate-config.py
   
   # Generate dashboard
   ./scripts/generate-dashboard.py
   
   # Upload to Grafana
   ./scripts/upload-dashboard-to-pi.sh
   ```

4. **Import remaining dashboards:**
   ```bash
   # Use Grafana UI or API to import:
   # - alerts-overview.json
   # - mobile-summary.json
   # - rpi-health.json
   # - sensor-details.json
   # - system-health.json
   # - watering-history.json
   
   # Example API import:
   curl -X POST http://localhost:3000/api/dashboards/import \
     -H "Content-Type: application/json" \
     -H "Authorization: Bearer <GRAFANA_API_KEY>" \
     -d @alerts-overview.json
   ```

### Step 10: Update ESP8266 Sensors

**All sensors need new InfluxDB write token after recovery.**

1. **Get write token from InfluxDB:**
   - InfluxDB UI → Load Data → API Tokens
   - Create new token: **Write access to sensor-readings bucket**
   - Copy token value

2. **Update firmware config:**
   ```bash
   cd ~/soil-sensor/firmware
   vim src/config.h
   
   # Update line 48:
   # INFLUX_TOKEN = "<NEW_WRITE_TOKEN>"
   ```

3. **Update sensors via OTA:**
   ```bash
   # See SENSOR_UPDATE_GUIDE.md for detailed OTA procedures
   # Or update manually via USB (7 sensors total)
   ```

---

## Troubleshooting

### InfluxDB Container Won't Start

**Problem:** `docker ps` shows InfluxDB constantly restarting.

**Solution:**
```bash
# Check logs
docker logs influxdb --tail 100

# Common issues:
# 1. Corrupted database files
sudo rm -rf /mnt/sensor-data/influxdb/data/*
docker restart influxdb

# 2. Permission issues
sudo chown -R $USER:$USER /mnt/sensor-data/influxdb
docker restart influxdb

# 3. Port already in use
sudo lsof -i :8086  # Find conflicting process
sudo kill <PID>
docker restart influxdb
```

### Grafana Shows "Bad Gateway" or Won't Load

**Problem:** Grafana dashboard returns 502 or doesn't load.

**Solution:**
```bash
# Check container status
docker ps | grep grafana
docker logs grafana --tail 50

# Common issues:
# 1. Container stopped
docker start grafana

# 2. Permission issues on data directory
sudo chown -R 472:472 /mnt/sensor-data/grafana
docker restart grafana

# 3. Corrupted database
sudo rm /mnt/sensor-data/grafana/data/grafana.db
docker restart grafana
# NOTE: This deletes dashboards - restore from backup!
```

### Cloudflare Tunnel Shows 503 Error

**Problem:** `https://soil.owenmedeiros.com` returns 503 Service Unavailable.

**Solution:**
```bash
# Check tunnel status
sudo systemctl status cloudflared
cloudflared tunnel info soil-sensor-grafana

# Check if Grafana is running
curl http://localhost:3000
docker ps | grep grafana

# Restart tunnel
sudo systemctl restart cloudflared

# Check tunnel logs
sudo journalctl -u cloudflared -f
```

### GPG Key Verification Failures (APT Install)

**Problem:** `apt-get install influxdb2` or `grafana` fails with GPG errors on Debian Trixie.

**Root Cause:** Debian Trixie uses `sqv` for GPG verification, which doesn't support InfluxData/Grafana repository format.

**Solution:** Use Docker installation (documented above) instead of APT packages.

**Technical Details:**
```bash
# Error message:
# E: Failed to fetch https://repos.influxdata.com/debian/dists/stable/InRelease
# E: The repository 'https://repos.influxdata.com/debian stable InRelease' is not signed.

# Why it happens:
# - Debian Trixie switched from gpgv to sqv for package verification
# - InfluxData repository uses older GPG format incompatible with sqv
# - Docker bypasses APT repository entirely
```

### USB Drive Not Mounting at Boot

**Problem:** `/mnt/sensor-data` is empty after reboot.

**Solution:**
```bash
# Check if drive is detected
lsblk

# Manual mount
sudo mount /dev/sda1 /mnt/sensor-data

# Check fstab entry
cat /etc/fstab | grep sensor-data

# Recreate fstab entry if missing
UUID=$(sudo blkid -s UUID -o value /dev/sda1)
echo "UUID=$UUID /mnt/sensor-data ext4 defaults,nofail 0 2" | sudo tee -a /etc/fstab

# Test
sudo umount /mnt/sensor-data
sudo mount -a
df -h | grep sensor-data
```

### Filesystem Corruption After Power Loss

**Problem:** Pi won't boot or shows filesystem errors after improper shutdown.

**Solution:**
```bash
# Boot Pi without USB drive connected
# SSH into Pi

# Check and repair USB filesystem
sudo fsck.ext4 -y /dev/sda1

# Check system config files
cat /etc/initramfs-tools/update-initramfs.conf
cat /etc/initramfs-tools/initramfs.conf

# If corrupted, restore defaults (see Step 2 above)
```

---

## Differences from Standard Installation

### Why Docker Instead of APT Packages?

**Standard `install.sh` approach:**
```bash
# InfluxDB via APT (FAILS on Debian Trixie)
wget -qO- https://repos.influxdata.com/influxdata-archive_compat.key | gpg --dearmor | sudo tee /usr/share/keyrings/influxdata-archive-keyring.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/influxdata-archive-keyring.gpg] https://repos.influxdata.com/debian stable main" | sudo tee /etc/apt/sources.list.d/influxdb.list
sudo apt-get update
sudo apt-get install influxdb2  # FAILS with GPG verification error
```

**Recovery approach (Docker):**
```bash
# InfluxDB via Docker (WORKS on all distributions)
docker run -d --name influxdb --restart always -p 8086:8086 \
  -v /mnt/sensor-data/influxdb/data:/var/lib/influxdb2 \
  influxdb:2.7.12
```

**Why This Works:**
- Docker bypasses APT repository entirely
- Uses official Docker Hub images (maintained by InfluxData/Grafana)
- No GPG key verification issues
- Portable across distributions
- Easier to update/rollback

### Configuration Differences

| Setting | Standard install.sh | Docker Recovery |
|---------|-------------------|-----------------|
| **InfluxDB data** | `/var/lib/influxdb2` | `/mnt/sensor-data/influxdb/data` |
| **Grafana data** | `/var/lib/grafana` | `/mnt/sensor-data/grafana/data` |
| **Auto-start** | systemd services | Docker `--restart always` |
| **Updates** | `apt-get upgrade` | `docker pull && docker run` |
| **Logs** | `journalctl -u influxdb` | `docker logs influxdb` |

### Manual Steps Not Automated

The following steps cannot be automated and must be done manually:

1. **InfluxDB token generation** (security requirement)
2. **Grafana datasource UID** (generated dynamically)
3. **Cloudflare Tunnel authentication** (requires browser login)
4. **ESP8266 firmware updates** (requires physical access or OTA setup)

---

## Post-Recovery Checklist

### Verify Services Running

```bash
# Check Docker containers
docker ps

# Expected output:
# CONTAINER ID   IMAGE                 STATUS
# <id>           influxdb:2.7.12      Up X minutes
# <id>           grafana/grafana      Up X minutes

# Check Cloudflare Tunnel
sudo systemctl status cloudflared
# Expected: active (running)

# Check public access
curl -I https://soil.owenmedeiros.com
# Expected: HTTP/2 200
```

### Verify Data Collection

```bash
# Query InfluxDB for recent readings
curl -s -XPOST "http://localhost:8086/api/v2/query?org=soil-monitoring" \
  -H "Authorization: Token <YOUR_READ_TOKEN>" \
  -H "Content-Type: application/vnd.flux" \
  -d 'from(bucket: "sensor-readings")
      |> range(start: -1h)
      |> filter(fn: (r) => r._measurement == "sensor_reading")
      |> last()' | jq

# Expected: JSON with recent sensor readings
```

### Update ESP8266 Sensors

**Critical:** All sensors need new InfluxDB write token.

```bash
# See firmware update section in Step 10
# Or consult AGENTS.md for detailed sensor update procedures
```

### Test Grafana Dashboards

1. Open: `https://soil.owenmedeiros.com`
2. Verify:
   - [ ] Main dashboard loads without errors
   - [ ] All sensor panels show data (or "No data" if sensors not updated yet)
   - [ ] Time range selector works
   - [ ] Dropdown filters work
   - [ ] Anonymous viewing works (incognito window)

### Configure Automated Backups

```bash
cd ~/soil-sensor/rpi-setup
sudo bash install-influx-cli.sh      # the backup needs the influx CLI on the host
sudo ./install-backup.sh             # scripts, unit, 03:00 timer, backup.env template
./install-backup.sh --check          # audit any time, no sudo
```

Then set up the off-device copy and the heartbeat below. Until you do, every
backup sits on the same USB drive as the data it protects, and a weekly Slack
message says so.

---

## Backup and Restore Procedures

There is one backup (`sensor-backup.sh`, every night at 03:00) and one restore
(`restore-influxdb.sh`). Both are tested in CI against the InfluxDB version in
`docker-compose.yml` (`tests/test-backup-restore.sh`): the backup is taken,
readings are deleted and put back, and an empty database is rebuilt from it.

### What a Night's Backup Holds

| Written to `/mnt/sensor-data/backups` | Contents |
|---|---|
| `influx_<timestamp>/` | `influx backup`: every bucket, plus users and tokens |
| `system_<timestamp>.tar.gz` | Grafana's database (`grafana/grafana.db`), all of `/mnt/sensor-data/config` (tokens, Slack webhook), the Cloudflare tunnel credentials, `/etc/default/grafana-server`, `docker-compose.yml` (under `files/`) |
| `export_<timestamp>.csv` | The last 30 days of readings, readable without InfluxDB |

Local copies are kept for 30 days. The directory is `chmod 700` because the
archive holds tokens.

A step that fails sends a Slack alert ("Soil sensor backup FAILED") and the
unit exits non-zero. Log: `/mnt/sensor-data/logs/backup.log`.

### Off-Device Copy (restic)

Without this, losing the USB drive loses the data and every backup of it.

```bash
sudo apt install restic

# 1. A password for the repository. STORE A COPY SOMEWHERE ELSE (password
#    manager). The repository cannot be read without it, and this file lives
#    on the drive you are protecting against losing.
( umask 077; openssl rand -base64 32 > /mnt/sensor-data/config/restic-password )

# 2. Where the copies go. Edit /mnt/sensor-data/config/backup.env:
#      RESTIC_REPOSITORY=sftp:user@nas:/backups/soil-sensor
#      RESTIC_PASSWORD_FILE=/mnt/sensor-data/config/restic-password
#    Any restic backend works (SFTP to another machine, Backblaze B2, an
#    S3-compatible bucket). For S3/B2 add the access keys to the same file.
#    The backup runs as root, so an SFTP target needs root's SSH key.

# 3. Run one backup and read the result. The first run creates the repository.
sudo systemctl start sensor-backup.service
tail -40 /mnt/sensor-data/logs/backup.log      # look for "Off-device copy complete"
```

The repository keeps 14 daily, 8 weekly and 12 monthly snapshots.

### Notice a Night With No Backup

A failed backup alerts through Slack. A backup that never ran (Pi off, timer
disabled, drive gone) cannot alert, so let an outside service notice the
silence: create a check at a dead-man service such as healthchecks.io with a
period of 1 day and a grace of a few hours, and put its ping URL in
`backup.env`:

```
BACKUP_HEARTBEAT_URL=https://hc-ping.com/<your-check-id>
```

The URL is pinged only after a night in which every step succeeded. The sensor
health check has the same thing for the alerting itself (`HEARTBEAT_URL` in
`soil-alerts.env`, see `docs/guides/SLACK_NOTIFICATIONS.md`).

### Check That a Backup Restores

```bash
sudo restore-influxdb.sh --list       # what is there
sudo restore-influxdb.sh --verify     # restore the newest into a scratch bucket, count, delete
```

`--verify` changes nothing that lasts. The nightly backup runs it on itself
every Sunday (`BACKUP_VERIFY=always` in `backup.env` for every night) and
alerts if the backup does not restore.

### Restore: Readings Were Deleted or Damaged

InfluxDB is running, but readings are missing (a bad delete, a bucket emptied
by mistake).

```bash
sudo restore-influxdb.sh --bucket                                  # newest backup
sudo restore-influxdb.sh --bucket /mnt/sensor-data/backups/influx_20261201_030012
```

The backup is restored into a scratch bucket and its readings are copied into
`sensor-readings`. The bucket keeps its ID, so the sensors' write token and
Grafana's read token keep working, and readings newer than the backup are kept.

### Restore: New Drive or New InfluxDB

The drive was replaced and InfluxDB is empty.

1. Bring up a fresh InfluxDB (Steps 3 to 5 above) and install the CLI and the
   scripts (`install-influx-cli.sh`, `install-backup.sh`).

2. Get the backup back from the off-device repository:
   ```bash
   export RESTIC_REPOSITORY=sftp:user@nas:/backups/soil-sensor
   export RESTIC_PASSWORD_FILE=~/restic-password      # the copy you kept elsewhere
   restic snapshots
   sudo -E restic restore latest --target /mnt/sensor-data/from-backup
   # -> /mnt/sensor-data/from-backup/mnt/sensor-data/backups/influx_<timestamp>/
   #    /mnt/sensor-data/from-backup/mnt/sensor-data/backups/system_<timestamp>.tar.gz
   ```

3. Restore everything, including users and tokens. Paste the new install's
   operator token when prompted, so it stays out of the shell history:
   ```bash
   read -rs INFLUX_ADMIN_TOKEN && export INFLUX_ADMIN_TOKEN
   sudo --preserve-env=INFLUX_ADMIN_TOKEN restore-influxdb.sh --full \
       /mnt/sensor-data/from-backup/mnt/sensor-data/backups/influx_<timestamp>
   ```
   This replaces everything in the new InfluxDB with the backup. The sensors'
   and Grafana's tokens from before work again, so no sensor needs reflashing.
   The token you just pasted stops working; the tokens from before are in the
   `config/` files restored in the next step.

4. Restore Grafana and the config files from the system archive:
   ```bash
   mkdir ~/system-restore
   sudo tar -xzf /mnt/sensor-data/from-backup/mnt/sensor-data/backups/system_<timestamp>.tar.gz -C ~/system-restore
   sudo ls -R ~/system-restore | head -40

   # Tokens, Slack webhook, alert settings
   sudo cp -a ~/system-restore/config/. /mnt/sensor-data/config/

   # Grafana: dashboards, datasources, users
   docker stop grafana
   sudo cp ~/system-restore/grafana/grafana.db /mnt/sensor-data/grafana/data/grafana.db
   sudo chown 472:472 /mnt/sensor-data/grafana/data/grafana.db
   docker start grafana

   # Cloudflare tunnel credentials and the rest are under files/ with their
   # original paths, e.g. files/etc/cloudflared -> /etc/cloudflared
   ```
   Delete `~/system-restore` and `/mnt/sensor-data/from-backup` when you are
   done: they hold tokens.

### Full System Backup (USB Drive)

An image of the whole drive, for moving to a new drive by hand. Not a
replacement for the nightly backup.

**Create backup:**
```bash
# Backup entire USB drive to external storage
sudo dd if=/dev/sda1 of=/path/to/external/sensor-data-backup-$(date +%Y%m%d).img bs=4M status=progress
```

**Restore backup:**
```bash
# WARNING: This overwrites all data on USB drive!
sudo dd if=/path/to/external/sensor-data-backup-20260610.img of=/dev/sda1 bs=4M status=progress
```

### Export Data for Migration

The nightly backup already writes the last 30 days as
`/mnt/sensor-data/backups/export_<timestamp>.csv`. For everything:

```bash
influx query \
  --org soil-monitoring \
  --token "$INFLUX_TOKEN" \
  'from(bucket: "sensor-readings")
   |> range(start: 0)
   |> pivot(rowKey:["_time"], columnKey: ["_field"], valueColumn: "_value")' \
  --raw > sensor-data-export-$(date +%Y%m%d).csv
```

---

## Additional Resources

- **InfluxDB Docker docs:** https://hub.docker.com/_/influxdb
- **Grafana Docker docs:** https://grafana.com/docs/grafana/latest/setup-grafana/installation/docker/
- **Cloudflare Tunnel docs:** https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/
- **Project repository:** https://github.com/omedeiro/soil-sensor

---

## Recovery Summary

**What we recovered:**
- ✅ Fresh Raspberry Pi OS installation
- ✅ InfluxDB 2.7.12 (Docker)
- ✅ Grafana (Docker, anonymous viewing enabled)
- ✅ Cloudflare Tunnel (public HTTPS access)
- ✅ USB drive filesystem (repaired corruption)
- ✅ Grafana dashboards deployed
- ✅ System configuration documented

**What needs manual attention after recovery:**
- ⚠️ Update ESP8266 sensors with new InfluxDB token (7 sensors)
- ⚠️ Change Grafana admin password from default
- ⚠️ Install the nightly backup and its off-device copy (`sudo ./install-backup.sh`, see [Backup and Restore Procedures](#backup-and-restore-procedures))
- ⚠️ Restore historical data from the backup (`restore-influxdb.sh --full`)

**Estimated recovery time:**
- Fresh install: ~2 hours
- With corrupted filesystem: +30 minutes
- With data restoration: +1-2 hours (depends on data size)

---

**Document version:** 1.0.0 (June 2026)  
**Last tested:** Raspberry Pi 5, Debian Trixie, Docker 27.x
