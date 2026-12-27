#!/usr/bin/env python3
"""Write the page as one self-contained HTML file filled with demo data.

For sharing a look at the design without running anything: the stylesheet,
script and a snapshot of the demo API responses are inlined, so the file makes
no requests. The range buttons work; nothing refreshes.

    ./build-preview.py preview.html
"""

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent


def build():
    sys.path.insert(0, str(HERE))
    import server

    config = server.load_config(server.DEFAULT_CONFIG)
    source = server.DemoSource(config)
    snapshot = {"api/status": server.build_status(source, config, demo=True)}
    for key in server.RANGES:
        snapshot[f"api/history?range={key}"] = server.build_history(source, config, key)

    static = HERE / "static"
    html = (static / "index.html").read_text(encoding="utf-8")
    data = json.dumps(snapshot, separators=(",", ":")).replace("</", "<\\/")
    replacements = {
        '<link rel="stylesheet" href="style.css">': f"<style>\n{(static / 'style.css').read_text(encoding='utf-8')}</style>",
        '<link rel="icon" href="favicon.ico" sizes="48x48">': "",
        '<link rel="icon" href="favicon.svg" type="image/svg+xml">': "",
        '<link rel="apple-touch-icon" href="apple-touch-icon.png">': "",
        '<script src="theme.js"></script>':
            f"<script>\n{(static / 'theme.js').read_text(encoding='utf-8')}</script>",
        '<script src="app.js"></script>':
            f"<script>window.SOIL_SNAPSHOT = {data};</script>\n"
            f"<script>\n{(static / 'app.js').read_text(encoding='utf-8')}</script>",
    }
    for old, new in replacements.items():
        if old not in html:
            raise SystemExit(f"index.html no longer contains: {old}")
        html = html.replace(old, new)
    return html


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__.strip().splitlines()[-1].strip())
    out = Path(sys.argv[1])
    out.write_text(build(), encoding="utf-8")
    print(f"wrote {out} ({out.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
