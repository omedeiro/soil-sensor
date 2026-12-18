/* Plant monitor front end. No dependencies.
   Data comes from /api/status and /api/history (see ../server.py). Every value
   from the API is written with textContent, never as HTML. */
(() => {
  "use strict";

  const SVG = "http://www.w3.org/2000/svg";
  const RANGES = ["6h", "24h", "7d", "30d"];
  const REFRESH_MS = 60000;
  const snapshot = window.SOIL_SNAPSHOT || null;   // set by build-preview.py only

  const $ = (id) => document.getElementById(id);
  const state = { status: null, history: null, range: savedRange(), failed: null };

  // ── Small helpers ─────────────────────────────────────────────────────────
  function el(tag, attrs, ...children) {
    const node = document.createElement(tag);
    for (const [key, value] of Object.entries(attrs || {})) {
      if (value === null || value === undefined || value === false) continue;
      if (key === "class") node.className = value;
      else if (key === "text") node.textContent = value;
      else node.setAttribute(key, value);
    }
    for (const child of children.flat()) {
      if (child === null || child === undefined || child === false) continue;
      node.append(child.nodeType ? child : document.createTextNode(String(child)));
    }
    return node;
  }

  function svg(tag, attrs, ...children) {
    const node = document.createElementNS(SVG, tag);
    for (const [key, value] of Object.entries(attrs || {})) {
      if (value !== null && value !== undefined) node.setAttribute(key, value);
    }
    for (const child of children) {
      if (child) node.append(child.nodeType ? child : document.createTextNode(String(child)));
    }
    return node;
  }

  function savedRange() {
    try {
      const value = localStorage.getItem("soil-range");
      return RANGES.includes(value) ? value : "7d";
    } catch (err) {
      return "7d";
    }
  }

  const nowS = () => Date.now() / 1000;
  const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;
  const fixed = (value, digits = 0) => (value === null || value === undefined ? "–" : value.toFixed(digits));

  function room(location) {
    if (!location) return "";
    const words = location.replace(/[-_]+/g, " ").trim();
    return words.charAt(0).toUpperCase() + words.slice(1);
  }

  function span(seconds) {
    if (seconds < 90) return "1 min";
    if (seconds < 3600) return `${Math.round(seconds / 60)} min`;
    if (seconds < 36 * 3600) return `${Math.round(seconds / 3600)} h`;
    return plural(Math.round(seconds / 86400), "day");
  }

  function ago(timestamp) {
    if (!timestamp) return "never";
    const seconds = nowS() - timestamp;
    return seconds < 60 ? "just now" : `${span(seconds)} ago`;
  }

  const clock = new Intl.DateTimeFormat(undefined, { hour: "numeric", minute: "2-digit" });
  const dayClock = new Intl.DateTimeFormat(undefined, { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
  const dayOnly = new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric" });
  const hourOnly = new Intl.DateTimeFormat(undefined, { hour: "numeric" });
  const at = (timestamp, format) => format.format(new Date(timestamp * 1000));

  function listNames(names) {
    if (names.length <= 1) return names.join("");
    return `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]}`;
  }

  const STATE_LABEL = { dry: "Needs water", soon: "Water soon", ok: "Doing fine", wet: "Well watered", offline: "Sensor offline", unknown: "No data" };
  const STATE_ORDER = { dry: 0, soon: 1, offline: 2, unknown: 3, ok: 4, wet: 5 };

  // ── Data ──────────────────────────────────────────────────────────────────
  async function api(path) {
    if (snapshot) {
      if (!(path in snapshot)) throw new Error("not in this preview");
      return snapshot[path];
    }
    const response = await fetch(path, { headers: { Accept: "application/json" }, cache: "no-store" });
    const body = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(body.error || `The server answered ${response.status}`);
    return body;
  }

  async function refresh() {
    try {
      const [status, history] = await Promise.all([api("api/status"), api(`api/history?range=${state.range}`)]);
      state.status = status;
      state.history = history;
      state.failed = null;
    } catch (err) {
      state.failed = err.message || "The request failed";
    }
    render();
  }

  async function setRange(range) {
    state.range = range;
    try { localStorage.setItem("soil-range", range); } catch (err) { /* private mode */ }
    markRange();
    document.body.classList.add("loading");
    try {
      state.history = await api(`api/history?range=${range}`);
      state.failed = null;
    } catch (err) {
      state.failed = err.message || "The request failed";
    }
    document.body.classList.remove("loading");
    render();
  }

  function markRange() {
    for (const button of $("range").querySelectorAll("button")) {
      button.setAttribute("aria-pressed", String(button.dataset.range === state.range));
    }
  }

  // ── Charts ────────────────────────────────────────────────────────────────
  function niceTicks(min, max, count) {
    if (min === max) { min -= 1; max += 1; }
    const raw = (max - min) / count;
    const power = Math.pow(10, Math.floor(Math.log10(raw)));
    const step = [1, 2, 2.5, 5, 10].map((m) => m * power).find((s) => s >= raw);
    const ticks = [];
    for (let v = Math.floor(min / step) * step; v <= max + step * 0.999; v += step) ticks.push(+v.toFixed(6));
    return ticks;
  }

  function timeTicks(from, to, width) {
    const target = Math.max(2, Math.floor(width / 64));
    const steps = [3600, 2 * 3600, 3 * 3600, 6 * 3600, 12 * 3600, 86400, 2 * 86400, 3 * 86400, 7 * 86400, 10 * 86400, 14 * 86400];
    const step = steps.find((s) => (to - from) / s <= target) || steps[steps.length - 1];
    const midnight = new Date(from * 1000);
    midnight.setHours(0, 0, 0, 0);
    let t = midnight.getTime() / 1000;
    while (t < from) t += step;
    const ticks = [];
    for (; t <= to; t += step) {
      const date = new Date(t * 1000);
      const wholeDay = step >= 86400 || date.getHours() === 0;
      ticks.push({ t, label: wholeDay ? dayOnly.format(date) : hourOnly.format(date) });
    }
    return ticks;
  }

  // Path segments, broken wherever the sensor was silent for longer than `gap`.
  function segments(points, gap) {
    const runs = [];
    let run = [];
    for (const point of points) {
      if (run.length && point[0] - run[run.length - 1][0] > gap) { runs.push(run); run = []; }
      run.push(point);
    }
    if (run.length) runs.push(run);
    return runs;
  }

  function nearest(points, t) {
    let lo = 0, hi = points.length - 1;
    if (hi < 0) return null;
    while (hi - lo > 1) {
      const mid = (lo + hi) >> 1;
      if (points[mid][0] < t) lo = mid; else hi = mid;
    }
    return Math.abs(points[lo][0] - t) <= Math.abs(points[hi][0] - t) ? points[lo] : points[hi];
  }

  /* opts: { series: [{name, tone, points}], from, to, gap, unit, digits,
             yMin, yMax (fixed domain, optional), ref: {value, label},
             drops: [{t, from, to}], height, label } */
  function drawChart(host) {
    const opts = host._chart;
    if (!opts) return;
    const width = Math.max(220, Math.floor(host.clientWidth));
    const height = opts.height || 180;
    const pad = { l: 34, r: 12, t: 12, b: 22 };
    const iw = width - pad.l - pad.r, ih = height - pad.t - pad.b;
    const all = opts.series.flatMap((s) => s.points);

    let yTicks;
    if (opts.yMin !== undefined) {
      yTicks = niceTicks(opts.yMin, opts.yMax, 4).filter((v) => v <= opts.yMax);
    } else if (all.length) {
      const values = all.map((p) => p[1]);
      const lo = Math.min(...values), hi = Math.max(...values);
      const margin = Math.max((hi - lo) * 0.12, 0.5);
      yTicks = niceTicks(lo - margin, hi + margin, 4);
    } else {
      yTicks = [0, 1];
    }
    const y0 = yTicks[0], y1 = yTicks[yTicks.length - 1];
    const x = (t) => pad.l + ((t - opts.from) / (opts.to - opts.from)) * iw;
    const y = (v) => pad.t + (1 - (v - y0) / (y1 - y0)) * ih;

    const root = svg("svg", { viewBox: `0 0 ${width} ${height}`, height, role: "img", "aria-label": opts.label, tabindex: 0 });

    for (const tick of yTicks) {
      root.append(svg("line", { class: tick === y0 ? "axis" : "grid", x1: pad.l, x2: width - pad.r, y1: y(tick), y2: y(tick) }));
      root.append(svg("text", { x: pad.l - 8, y: y(tick) + 4, "text-anchor": "end" }, String(tick)));
    }
    for (const tick of timeTicks(opts.from, opts.to, iw)) {
      const tx = x(tick.t);
      const anchor = tx < pad.l + 20 ? "start" : tx > width - pad.r - 20 ? "end" : "middle";
      root.append(svg("text", { x: tx, y: height - 5, "text-anchor": anchor }, tick.label));
    }

    if (!all.length) {
      root.append(svg("text", { class: "empty", x: pad.l + iw / 2, y: pad.t + ih / 2, "text-anchor": "middle" }, "No readings in this range"));
      host.replaceChildren(root);
      return;
    }

    for (const series of opts.series) {
      const group = svg("g", { class: `t-${series.tone}` });
      for (const run of segments(series.points, opts.gap)) {
        const line = run.map((p, i) => `${i ? "L" : "M"}${x(p[0]).toFixed(1)},${y(p[1]).toFixed(1)}`).join("");
        if (opts.series.length === 1 && run.length > 1) {
          group.append(svg("path", { class: "area", d: `${line}L${x(run[run.length - 1][0]).toFixed(1)},${y(y0)}L${x(run[0][0]).toFixed(1)},${y(y0)}Z` }));
        }
        group.append(svg("path", { class: "line", d: run.length > 1 ? line : `${line}l0.01,0` }));
      }
      const last = series.points[series.points.length - 1];
      if (last) group.append(svg("circle", { class: "mark", cx: x(last[0]), cy: y(last[1]), r: 4 }));
      root.append(group);
    }

    if (opts.ref) {
      root.append(svg("line", { class: "ref", x1: pad.l, x2: width - pad.r, y1: y(opts.ref.value), y2: y(opts.ref.value) }));
      // Keep the label on the side of the line the data is not on.
      const latest = all[all.length - 1][1];
      root.append(svg("text", { x: pad.l + 6, y: y(opts.ref.value) + (latest < opts.ref.value ? -6 : 14) }, opts.ref.label));
    }

    const drops = (opts.drops || []).filter((d) => d.t >= opts.from && d.t <= opts.to);
    for (const drop of drops) {
      const dx = x(drop.t).toFixed(1);
      root.append(svg("line", { class: "dropline", x1: dx, x2: dx, y1: pad.t, y2: y(y0) }));
      root.append(svg("path", { class: "drop", transform: `translate(${dx},${pad.t})`, d: "M0,-7C3,-3 4.5,-1 4.5,1.5A4.5,4.5 0 1 1 -4.5,1.5C-4.5,-1 -3,-3 0,-7Z" }));
    }

    // Hover layer: a crosshair that snaps to the nearest reading, one tooltip for every series.
    const cross = svg("line", { class: "cross", y1: pad.t, y2: y(y0), visibility: "hidden" });
    const dots = opts.series.map((s) => svg("circle", { class: `mark t-${s.tone}`, r: 4.5, visibility: "hidden" }));
    root.append(cross, ...dots);
    const timeline = [...new Set(all.map((p) => p[0]))].sort((a, b) => a - b).map((t) => [t]);
    let cursor = null;

    function show(t, clientX, clientY) {
      const snapped = nearest(timeline, t);
      if (!snapped) return;
      cursor = snapped[0];
      cross.setAttribute("x1", x(cursor));
      cross.setAttribute("x2", x(cursor));
      cross.setAttribute("visibility", "visible");
      const rows = [];
      opts.series.forEach((series, i) => {
        const point = nearest(series.points, cursor);
        const close = point && Math.abs(point[0] - cursor) <= opts.gap;
        dots[i].setAttribute("visibility", close ? "visible" : "hidden");
        if (close) {
          dots[i].setAttribute("cx", x(point[0]));
          dots[i].setAttribute("cy", y(point[1]));
          rows.push(el("div", { class: `row t-${series.tone}` }, el("i"), el("b", { text: `${point[1].toFixed(opts.digits)}${opts.unit}` }),
            opts.series.length > 1 ? el("span", { text: series.name }) : null));
        }
      });
      const watered = drops.find((d) => Math.abs(d.t - cursor) <= opts.gap);
      const tip = $("tip");
      if (watered) rows.push(el("div", { class: "note", text: `Watered: ${fixed(watered.from)}% to ${fixed(watered.to)}%` }));
      tip.replaceChildren(el("div", { class: "when", text: at(cursor, dayClock) }), ...rows);
      tip.hidden = false;
      const box = tip.getBoundingClientRect();
      const left = clientX + 14 + box.width > window.innerWidth ? clientX - 14 - box.width : clientX + 14;
      tip.style.left = `${Math.max(8, left)}px`;
      tip.style.top = `${Math.max(8, Math.min(window.innerHeight - box.height - 8, clientY - box.height - 12))}px`;
    }

    function hide() {
      cursor = null;
      cross.setAttribute("visibility", "hidden");
      dots.forEach((dot) => dot.setAttribute("visibility", "hidden"));
      $("tip").hidden = true;
    }

    root.addEventListener("pointermove", (event) => {
      const box = root.getBoundingClientRect();
      const t = opts.from + ((event.clientX - box.left - pad.l) / iw) * (opts.to - opts.from);
      show(t, event.clientX, event.clientY);
    });
    root.addEventListener("pointerdown", (event) => root.dispatchEvent(new PointerEvent("pointermove", event)));
    root.addEventListener("pointerleave", hide);
    root.addEventListener("blur", hide);
    root.addEventListener("keydown", (event) => {
      if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
      event.preventDefault();
      const index = cursor === null ? timeline.length - 1 : timeline.findIndex((p) => p[0] === cursor) + (event.key === "ArrowLeft" ? -1 : 1);
      const point = timeline[Math.max(0, Math.min(timeline.length - 1, index))];
      const box = root.getBoundingClientRect();
      show(point[0], box.left + x(point[0]), box.top + pad.t + 40);
    });

    host.replaceChildren(root);
  }

  function chart(opts) {
    const host = el("div", { class: "chart" });
    host._chart = opts;
    resizer.observe(host);
    return host;
  }

  // Replace a chart grid, letting go of the charts that were in it.
  function swap(container, cards) {
    for (const old of container.querySelectorAll(".chart")) resizer.unobserve(old);
    container.replaceChildren(...cards);
  }

  const resizer = new ResizeObserver((entries) => {
    for (const entry of entries) {
      const host = entry.target;
      const width = Math.floor(entry.contentRect.width);
      if (host._width !== width) { host._width = width; drawChart(host); }
    }
  });

  // A bare trend line for cards and tiles. yMin/yMax fixed keeps cards comparable.
  function sparkline(points, { yMin, yMax, ref, label }) {
    const w = 200, h = 44, pad = 5;
    const root = svg("svg", { class: "spark", viewBox: `0 0 ${w} ${h}`, preserveAspectRatio: "none", role: "img", "aria-label": label });
    if (points.length < 2) return root;
    if (yMin === undefined) {
      const values = points.map((p) => p[1]);
      const lo = Math.min(...values), hi = Math.max(...values), margin = Math.max((hi - lo) * 0.2, 0.5);
      yMin = lo - margin; yMax = hi + margin;
    }
    const t0 = points[0][0], t1 = points[points.length - 1][0];
    const x = (t) => pad + ((t - t0) / (t1 - t0)) * (w - 2 * pad);
    const y = (v) => pad + (1 - (Math.max(yMin, Math.min(yMax, v)) - yMin) / (yMax - yMin)) * (h - 2 * pad);
    const line = points.map((p, i) => `${i ? "L" : "M"}${x(p[0]).toFixed(1)},${y(p[1]).toFixed(1)}`).join("");
    root.append(svg("path", { class: "area", d: `${line}L${x(t1)},${h}L${x(t0)},${h}Z` }));
    if (ref !== undefined) root.append(svg("line", { class: "ref", x1: 0, x2: w, y1: y(ref), y2: y(ref), "vector-effect": "non-scaling-stroke" }));
    root.append(svg("path", { class: "line", d: line, "vector-effect": "non-scaling-stroke" }));
    return root;
  }

  // ── Sections ──────────────────────────────────────────────────────────────
  function renderLive() {
    const live = $("live"), status = state.status;
    live.className = "live";
    if (!status) {
      $("live-text").textContent = state.failed ? "Not connected" : "Loading";
      if (state.failed) live.classList.add("bad");
      return;
    }
    if (status.demo) {
      live.classList.add("demo");
      $("live-text").textContent = "Demo data";
    } else if (state.failed || status.stale) {
      live.classList.add("bad");
      $("live-text").textContent = `Last update ${ago(status.generated_at)}`;
    } else {
      live.classList.add("ok");
      $("live-text").textContent = `Updated ${at(status.generated_at, clock)}`;
    }
  }

  function renderNotice() {
    const notice = $("notice"), status = state.status;
    const problem = state.failed || (status && status.stale && status.error);
    notice.hidden = !problem;
    notice.className = status ? "notice" : "notice error";
    if (!problem) return;
    notice.textContent = status
      ? `Can't reach the database right now (${problem}). Showing what it said at ${at(status.generated_at, clock)}.`
      : `Can't load plant data: ${problem}. The page will keep trying every minute.`;
  }

  function renderSummary(status) {
    const { plants, climate, counts, pi } = status;
    const dry = plants.filter((p) => p.state === "dry");
    const soon = plants.filter((p) => p.state === "soon").sort((a, b) => a.drying.days - b.drying.days);
    const silent = [...plants, ...climate].filter((d) => !d.online && d.last_seen);
    const sentences = [];
    let headline;
    if (dry.length) {
      headline = dry.length === 1 ? `${dry[0].plant} needs water` : `${dry.length} plants need water`;
      sentences.push(dry.length === 1
        ? `It is at ${fixed(dry[0].moisture)}%, below its ${fixed(dry[0].low)}% line.`
        : `${listNames(dry.map((p) => `${p.plant} (${fixed(p.moisture)}%)`))} are below their dry lines.`);
    } else if (plants.length) {
      headline = soon.length ? "Nothing needs water today" : `All ${plural(plants.length, "plant")} are fine`;
    } else {
      headline = "No plants configured";
    }
    if (soon.length) {
      sentences.push(`${listNames(soon.map((p) => p.plant))} will need water in about ${span(Math.max(soon[0].drying.days, 0.5) * 86400)}.`);
    }
    if (silent.length) {
      sentences.push(`${listNames(silent.map((d) => d.plant || d.label))}: sensor silent for ${span(nowS() - Math.min(...silent.map((d) => d.last_seen)))}.`);
    }
    if (!sentences.length && plants.length) {
      const next = plants.filter((p) => p.drying && p.drying.days !== null).sort((a, b) => a.drying.days - b.drying.days)[0];
      sentences.push(next ? `Next up is ${next.plant}, in about ${span(next.drying.days * 86400)}.` : "No pot is drying out fast enough to estimate the next watering.");
    }
    $("headline").textContent = headline;
    $("lede").textContent = sentences.join(" ");

    const facts = [el("li", {}, el("span", { class: "k", text: "Sensors online" }),
      el("span", { class: "v" }, `${counts.online}`, el("small", { text: `of ${counts.sensors}` })))];
    for (const place of climate) {
      if (place.temperature_f === null) continue;
      facts.push(el("li", {}, el("span", { class: "k", text: room(place.location) || place.label }),
        el("span", { class: "v" }, `${fixed(place.temperature_f)}°F`, el("small", { text: `${fixed(place.humidity)}% RH` }))));
    }
    if (pi && pi.cpu_temp !== null) {
      facts.push(el("li", {}, el("span", { class: "k", text: "Raspberry Pi" }),
        el("span", { class: "v" }, pi.online ? "Up" : "Silent", el("small", { text: `${fixed(pi.cpu_temp)}°C` }))));
    }
    $("facts").replaceChildren(...facts);
  }

  function dryingNote(plant) {
    if (plant.state === "offline" || plant.state === "unknown") return ["Last heard ", el("b", { text: ago(plant.last_seen) })];
    const drying = plant.drying;
    if (!drying) return ["Trend ", el("b", { text: "not enough data" })];
    if (plant.state === "dry") return ["Below ", el("b", { text: `${fixed(plant.low)}% line` })];
    if (drying.days !== null && drying.days <= 30) return ["Dry in ", el("b", { text: `~${span(Math.max(drying.days, 0.5) * 86400)}` })];
    if (drying.rate <= -0.25) return ["Dry in ", el("b", { text: "30+ days" })];
    return [el("b", { text: drying.rate >= 1 ? "Rising" : "Holding steady" })];
  }

  function renderPlants(status) {
    const sorted = [...status.plants].sort((a, b) =>
      STATE_ORDER[a.state] - STATE_ORDER[b.state] || (a.moisture ?? 999) - (b.moisture ?? 999));
    $("cards").replaceChildren(...sorted.map((plant) => {
      const label = STATE_LABEL[plant.state];
      return el("a", { class: `card ${plant.state}`, href: `#chart-${plant.id}`, "aria-label": `${plant.plant}: ${fixed(plant.moisture)}%, ${label}. Show history.` },
        el("div", { class: "card-top" },
          el("div", {}, el("h3", { text: plant.plant }), el("div", { class: "where", text: room(plant.location) })),
          el("span", { class: `pill ${plant.state}`, text: label })),
        el("div", { class: "reading" }, fixed(plant.moisture), el("span", { class: "unit", text: "%" })),
        sparkline(plant.spark, { yMin: 0, yMax: 100, ref: plant.low, label: `${plant.plant} moisture, last 7 days` }),
        el("div", { class: "card-facts" },
          el("span", {}, "Watered ", el("b", { text: plant.last_watered ? ago(plant.last_watered) : "30+ days ago" })),
          el("span", {}, ...dryingNote(plant))));
    }));
  }

  function renderHistory(status, history) {
    const gap = Math.max(history.every_s * 3, 1200);
    swap($("charts"), status.plants.map((plant) => {
      const points = history.moisture[plant.id] || [];
      return el("article", { class: "chart-card", id: `chart-${plant.id}` },
        el("div", { class: "chart-head" },
          el("h3", {}, plant.plant, el("span", { class: "where", text: room(plant.location) })),
          el("span", { class: "now", text: plant.moisture === null ? "" : `${fixed(plant.moisture)}%` })),
        chart({
          series: [{ name: plant.plant, tone: "water", points }],
          from: history.from, to: history.to, gap, unit: "%", digits: 1,
          yMin: 0, yMax: 100, ref: { value: plant.low, label: `Dry below ${fixed(plant.low)}%` },
          drops: plant.waterings, height: 190,
          label: `${plant.plant} soil moisture over the last ${history.range}. Use the arrow keys to read values.`,
        }));
    }));
  }

  function renderWaterings(status) {
    const rows = [];
    for (const plant of status.plants) {
      plant.waterings.forEach((event, i) => rows.push({ plant, event, previous: i ? plant.waterings[i - 1].t : null }));
    }
    rows.sort((a, b) => b.event.t - a.event.t);
    const body = rows.slice(0, 15).map(({ plant, event, previous }) => el("tr", {},
      el("td", {}, plant.plant, el("span", { class: "sub", text: room(plant.location) })),
      el("td", {}, at(event.t, dayClock), el("span", { class: "sub", text: ago(event.t) })),
      el("td", { class: "num" }, `${fixed(event.from)}% → ${fixed(event.to)}%`),
      el("td", { class: "num muted", text: previous ? `${span(event.t - previous)} after the one before` : "First in 30 days" })));
    $("water-table").replaceChildren(
      el("thead", {}, el("tr", {}, el("th", { text: "Plant" }), el("th", { text: "When" }), el("th", { class: "num", text: "Moisture" }), el("th", { class: "num", text: "Interval" }))),
      el("tbody", {}, body.length ? body : el("tr", { class: "empty-row" }, el("td", { colspan: 4, text: "No waterings detected in the last 30 days." }))));
  }

  function renderClimate(status, history) {
    const gap = Math.max(history.every_s * 3, 1200);
    const rooms = status.climate;
    $("climate").hidden = rooms.length === 0;
    const panels = [
      { title: "Temperature", field: "temperature_f", unit: "°F", now: (r) => r.temperature_f },
      { title: "Humidity", field: "humidity", unit: "%", now: (r) => r.humidity },
    ];
    swap($("climate-charts"), panels.map((panel) => {
      const series = rooms.map((place, i) => ({
        name: room(place.location) || place.label, tone: `room-${(i % 4) + 1}`,
        points: (history.climate[place.id] || {})[panel.field] || [], place,
      }));
      return el("article", { class: "chart-card" },
        el("div", { class: "chart-head" }, el("h3", { text: panel.title })),
        el("div", { class: "legend" }, series.map((s) => el("span", { class: `t-${s.tone}` }, el("i"), s.name,
          el("b", { text: panel.now(s.place) === null ? "–" : `${fixed(panel.now(s.place), 1)}${panel.unit}` }),
          s.place.online ? null : "(offline)"))),
        chart({
          series, from: history.from, to: history.to, gap, unit: panel.unit, digits: 1, height: 200,
          label: `${panel.title} by room over the last ${history.range}. Use the arrow keys to read values.`,
        }));
    }));
  }

  function signal(rssi) {
    if (rssi === null) return "–";
    return `${rssi >= -60 ? "Strong" : rssi >= -70 ? "Fair" : "Weak"} (${fixed(rssi)} dBm)`;
  }

  function renderSystem(status, history) {
    const pi = status.pi;
    const tiles = [];
    if (pi) {
      const trend = (field) => sparkline(history.pi[field] || [], { label: `${field} over the last ${history.range}` });
      tiles.push(
        el("div", { class: "tile" }, el("span", { class: "k", text: "Pi processor" }), el("span", { class: "v" }, fixed(pi.cpu_percent), el("small", { text: "%" })), trend("cpu_percent")),
        el("div", { class: "tile" }, el("span", { class: "k", text: "Pi temperature" }), el("span", { class: "v" }, fixed(pi.cpu_temp), el("small", { text: "°C" })), trend("cpu_temp")),
        el("div", { class: "tile" }, el("span", { class: "k", text: "Pi memory" }), el("span", { class: "v" }, fixed(pi.ram_percent), el("small", { text: "%" })), trend("ram_percent")),
        el("div", { class: "tile" }, el("span", { class: "k", text: "Data drive" }), el("span", { class: "v" }, fixed(pi.disk_percent), el("small", { text: "% full" })),
          el("span", { class: "note", text: pi.disk_free_gb === null ? "" : `${fixed(pi.disk_free_gb)} GB free` })),
        el("div", { class: "tile" }, el("span", { class: "k", text: "Pi uptime" }), el("span", { class: "v", text: pi.uptime_seconds === null ? "–" : span(pi.uptime_seconds) }),
          el("span", { class: "note", text: pi.online ? `Reported ${ago(pi.last_seen)}` : `Silent since ${ago(pi.last_seen)}` })));
    }
    $("pi-tiles").replaceChildren(...tiles);
    $("pi-tiles").hidden = tiles.length === 0;

    const devices = [...status.plants.map((p) => ({ ...p, name: p.plant, kind: "Soil" })),
      ...status.climate.map((c) => ({ ...c, name: c.label, kind: "Climate" }))];
    $("sensor-table").replaceChildren(
      el("thead", {}, el("tr", {}, ["Sensor", "Status", "Last heard", "Wi-Fi signal", "Running for", "Firmware"].map((text) => el("th", { text })))),
      el("tbody", {}, devices.map((device) => el("tr", {},
        el("td", {}, device.name, el("span", { class: "sub", text: `${device.id} · ${device.kind} · ${room(device.location)}` })),
        el("td", {}, el("span", { class: `pill ${device.online ? "online" : "offline"}`, text: device.online ? "Online" : "Offline" })),
        el("td", { text: ago(device.last_seen) }),
        el("td", { text: signal(device.rssi) }),
        el("td", { text: device.uptime === null ? "–" : span(device.uptime) }),
        el("td", { class: "muted", text: device.firmware || "–" })))));

    const names = Object.fromEntries(devices.map((d) => [d.id, d.name]));
    const events = status.events.slice(0, 12).map((event) => el("div", { class: "event" },
      el("time", { datetime: new Date(event.t * 1000).toISOString(), title: at(event.t, dayClock), text: ago(event.t) }),
      el("div", { class: "what" }, `${names[event.device] || event.device} `, el("code", { text: event.type }), event.reason ? el("span", { text: ` ${event.reason}` }) : null)));
    $("events").replaceChildren(el("h3", { text: "Device events, last 7 days" }),
      ...(events.length ? events : [el("div", { class: "event" }, el("time", {}), el("div", { class: "what" }, el("span", { text: "Nothing reported." })))]));
  }

  function render() {
    renderLive();
    renderNotice();
    const { status, history } = state;
    if (!status || !history) {
      if (state.failed) {
        $("headline").textContent = "No data yet";
        $("lede").textContent = "The site is up but has not been able to read the database.";
      }
      return;
    }
    renderSummary(status);
    renderPlants(status);
    renderHistory(status, history);
    renderWaterings(status);
    renderClimate(status, history);
    renderSystem(status, history);
    $("foot-text").textContent = status.demo
      ? "Demo data, generated by the server. No sensors were read."
      : `A sensor counts as offline after ${span(status.offline_after_s)} of silence. Times are in your local time zone.`;
  }

  // ── Start ─────────────────────────────────────────────────────────────────
  $("range").addEventListener("click", (event) => {
    const button = event.target.closest("button[data-range]");
    if (button && button.dataset.range !== state.range) setRange(button.dataset.range);
  });
  markRange();
  refresh();
  if (!snapshot) {
    setInterval(() => { if (!document.hidden) refresh(); }, REFRESH_MS);
    document.addEventListener("visibilitychange", () => {
      if (!document.hidden && state.status && nowS() - state.status.generated_at > REFRESH_MS / 1000) refresh();
    });
  }
})();
