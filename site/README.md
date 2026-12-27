# Plant monitoring site

A standalone replacement for the Grafana dashboards: one page that answers
"does anything need water?" first, then shows the history behind it.

```
browser ──► site/server.py ──► InfluxDB (:8086)
            (Python stdlib,     read-only token,
             port 8088)         fixed queries
```

What is on the page:

- **Summary**: which plants need water now, which will soon, and any silent sensor.
- **Plants**: one card per plant with its moisture, state, 7-day trend, when it
  was last watered and an estimate of when it will be dry.
- **Moisture history**: a chart per plant over 6 hours, 24 hours, 7 days or
  30 days, with the dry line and a marker at each watering.
- **Watering log**: every watering detected in the last 30 days.
- **Room climate**: temperature and humidity per room.
- **System**: each sensor's status, signal, uptime and firmware, the Pi's
  health, and recent device events.

The page follows the device's light or dark setting. The sun/moon button in the
top bar switches to the other theme and the browser remembers it; switching
back to the device's own theme makes the page follow the device again.

Plants, rooms and thresholds come from `sensors-config.json`, the same file
the Grafana dashboards and Slack alerts use. There is nothing to regenerate
when it changes: restart the service.

## Try it without a database

```bash
./site/server.py --demo          # then open http://localhost:8088
./site/build-preview.py out.html # the same thing as one shareable file
```

Demo data is synthetic and the page says so.

## Run it on the Pi

```bash
cd ~/soil-sensor && git pull
./site/install.sh
```

The service runs from whichever checkout `install.sh` is in. To run the site
without updating the Pi's main checkout (and the scripts its timers use), give
it a checkout of its own and update that one instead:

```bash
git clone https://github.com/omedeiro/soil-sensor.git ~/soil-site && ~/soil-site/site/install.sh
cd ~/soil-site && git pull && systemctl --user restart soil-site    # later updates
```

The script needs no sudo. It installs a user-level systemd service
(`systemctl --user status soil-site`), creates
`/mnt/sensor-data/config/soil-site.env` (chmod 600) and checks that the site
can read InfluxDB. Settings are documented in `soil-site.env.example`.

Use a read-only token. The site only ever queries, and the token never leaves
the Pi: the browser talks to `server.py`, not to InfluxDB.

Grafana is not touched and keeps working next to the site, on port 3000.

### The public address

`soil.owenmedeiros.com` serves this site (since 2026-12-25). It reaches the Pi
through the Cloudflare Tunnel `soil-sensor-grafana`, whose route sends that
hostname to `http://localhost:8088`.

The tunnel is Cloudflare-managed: the route is stored in Cloudflare, and the
`ingress:` block in `/etc/cloudflared/config.yml` on the Pi (which still names
port 3000) is ignored. That migration is one-way. To change where the public
address goes, edit the tunnel's published application route in the Cloudflare
dashboard (Networking, Tunnels, `soil-sensor-grafana`, Routes), or `PUT` the
tunnel's `configurations` through the API. No sudo and no restart on the Pi:
`cloudflared` applies the new route when Cloudflare pushes it.

Grafana stays reachable on the home network at port 3000. To make it public
again, set the route's service back to `http://localhost:3000`.

The site is built to be public: it is read-only, the only request input is the
time range (one of four fixed values), responses are cached so page views
cannot load the database, and sensor IP and MAC addresses are never sent.

## How the numbers are worked out

| Fact | Rule |
| --- | --- |
| Needs water | latest moisture is below the plant's `thresholds.low` (the Grafana "Needs Water" rule) |
| Water soon | the estimate below says it will cross that line within 2 days |
| Well watered | at or above `thresholds.medium` |
| Sensor offline | no reading or heartbeat for 15 minutes (the same figure `check-sensor-health.sh` alerts on) |
| Watering | moisture rises 8 points or more within 45 minutes (the watering-history dashboard's rule); rises within 3 hours are one watering |
| Dry in N days | a straight line fitted to the readings since the last watering (at most 3 days), extended to the dry line |

The estimate is a rough guide: pots dry faster when wet and slower when nearly
dry, so it tends to be early.

## API

| Endpoint | Returns | Cached |
| --- | --- | --- |
| `GET /api/status` | plants, climate sensors, Pi, events, counts | 60 s |
| `GET /api/history?range=6h\|24h\|7d\|30d` | moisture, climate and Pi series | 60 s to 10 min |
| `GET /healthz` | `ok` | no |

If InfluxDB stops answering, the site keeps serving the last good response
marked `"stale": true` and the page says so.

## Tests

```bash
./tests/test-site.py
```

Runs the real server against a fake InfluxDB: plant states, watering
detection, caching, the range whitelist, that the token and sensor addresses
never appear in a response, and that every query only names measurements and
fields listed in `influx-schema.json`. CI runs it.
