// Light/dark theme. Loaded in <head> so a saved choice applies before the first
// paint. With nothing saved the page follows the device. The button in the top
// bar flips to the other theme and saves that choice, unless the flip lands on
// the device's own theme: then the saved choice is dropped and the page follows
// the device again.
(() => {
  "use strict";

  const KEY = "soil-theme";
  const root = document.documentElement;
  const system = window.matchMedia("(prefers-color-scheme: dark)");
  const metas = Array.from(document.querySelectorAll('meta[name="theme-color"]'))
    .map((meta) => ({ meta, own: meta.content, dark: meta.media.includes("dark") }));

  function saved() {
    try {
      const value = localStorage.getItem(KEY);
      return value === "light" || value === "dark" ? value : null;
    } catch (err) {
      return null;
    }
  }

  function save(theme) {
    try {
      if (theme) localStorage.setItem(KEY, theme);
      else localStorage.removeItem(KEY);
    } catch (err) { /* private mode: the choice lasts until the page closes */ }
  }

  const systemTheme = () => (system.matches ? "dark" : "light");
  const current = () => root.dataset.theme || systemTheme();

  function apply(choice) {
    if (choice) root.dataset.theme = choice;
    else delete root.dataset.theme;
    // The browser's own chrome (phone status bar, Safari tab bar) follows too.
    const forced = choice && metas.find((entry) => entry.dark === (choice === "dark"));
    for (const entry of metas) entry.meta.content = forced ? forced.own : entry.own;
    label();
  }

  function label() {
    const button = document.getElementById("theme-toggle");
    if (!button) return;
    const text = `Switch to ${current() === "dark" ? "light" : "dark"} theme`;
    button.setAttribute("aria-label", text);
    button.title = text;
  }

  function toggle() {
    const next = current() === "dark" ? "light" : "dark";
    const choice = next === systemTheme() ? null : next;
    save(choice);
    apply(choice);
  }

  apply(saved());

  system.addEventListener("change", label);
  // Another tab changed the theme: follow it.
  window.addEventListener("storage", (event) => {
    if (event.key === KEY || event.key === null) apply(saved());
  });
  document.addEventListener("DOMContentLoaded", () => {
    const button = document.getElementById("theme-toggle");
    if (!button) return;
    button.addEventListener("click", toggle);
    button.hidden = false;
    label();
  });
})();
