#!/usr/bin/env python3
"""Compare the design boards with pictures of the running app.

  Scripts/compare-boards.py --boards <folder with *.dc.html and canvas.json> \
                            --app <folder with board-NN.png> --out <folder>

Writes <out>/index.html (self-contained: board and app side by side, an
overlay slider, a difference number, a list of boards with no app picture),
<out>/boards/NN.png (the board drawn at 1180x760) and <out>/pairs/NN.png
(board left, app right) for agents that look at pictures.

Standard library only, plus macOS `sips` and headless Chrome. The boards stay
outside the repo: nothing from them is copied into code. Boards written with
{{ }} need their component script; support.js is not available locally, so a
small stand-in below runs renderVals() and fills the {{ }} values and loops.
"""
import argparse
import base64
import html
import json
import os
import re
import shutil
import subprocess
import sys
import signal
import tempfile
import time

W, H = 1180, 760          # the window inside a board, in points
PAGE_W, PAGE_H = 1240, 820
INSET = 30                # the window sits at (30,30) in the page
CHROME = os.environ.get(
    "CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")

# Stand-in for the missing ./support.js: base class, then expand sc-for loops
# and {{ path }} values from renderVals(). Handlers are dropped (static draw).
STAND_IN = r"""<script>
class DCLogic{constructor(){this.props={};}
setState(s){Object.assign(this.state,s);}}
document.addEventListener('DOMContentLoaded',()=>{
const s=document.querySelector('script[data-dc-script]');
let vals={};
try{const C=new Function(s.textContent+';return Component')();
const c=new C();vals=c.renderVals?c.renderVals():{};}
catch(e){document.title='STANDIN-ERROR '+e;}
const look=(p,sc)=>{const k=p.trim().split('.');
for(let i=sc.length-1;i>=0;i--){if(k[0] in sc[i]){let v=sc[i][k[0]];
for(const x of k.slice(1))v=v==null?v:v[x];return v;}}return undefined;};
const css=o=>Object.entries(o).map(([k,v])=>k.replace(/[A-Z]/g,m=>'-'+m.toLowerCase())+':'+v).join(';');
const fill=(str,sc)=>str.replace(/\{\{([^}]*)\}\}/g,(m,p)=>{const v=look(p,sc);
return v==null||typeof v==='function'?'':typeof v==='object'?css(v):v;});
const walk=(el,sc)=>{
for(const a of [...(el.attributes||[])]){
if(!a.value.includes('{{'))continue;
const m=a.value.match(/^\s*\{\{([^}]*)\}\}\s*$/);
if(m&&typeof look(m[1],sc)==='function'){el.removeAttribute(a.name);continue;}
el.setAttribute(a.name,fill(a.value,sc));}
for(const n of [...el.childNodes]){
if(n.nodeType===3){if(n.nodeValue.includes('{{'))n.nodeValue=fill(n.nodeValue,sc);}
else if(n.nodeType===1){
if(n.localName==='sc-for'){
const list=look(n.getAttribute('list').replace(/[{}]/g,''),sc)||[];
const as=n.getAttribute('as')||'item';
const frag=document.createDocumentFragment();
for(const it of list){const o={};o[as]=it;
for(const ch of [...n.childNodes]){const cl=ch.cloneNode(true);
frag.appendChild(cl);if(cl.nodeType===1)walk(cl,[...sc,o]);
else if(cl.nodeType===3)cl.nodeValue=fill(cl.nodeValue,[...sc,o]);}}
n.replaceWith(frag);}
else walk(n,sc);}}};
walk(document.body,[vals]);
});
</script>"""


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def chrome_shot(url, out, width, height, profile):
    """One headless Chrome screenshot at 1x. Returns True when the file exists."""
    if os.path.exists(out):
        os.remove(out)
    # Chrome writes the picture at once but can hang for a minute tearing
    # down, so wait for the file, then stop our own Chrome (its process group).
    proc = subprocess.Popen(
        [CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars",
         "--no-first-run", "--force-device-scale-factor=1",
         f"--user-data-dir={profile}", f"--window-size={width},{height}",
         "--virtual-time-budget=5000", f"--screenshot={out}", url],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True)
    deadline = time.time() + 90
    last = -1
    while time.time() < deadline and proc.poll() is None:
        size = os.path.getsize(out) if os.path.exists(out) else -1
        if size > 0 and size == last:
            break
        last = size
        time.sleep(0.4)
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):  # already ended, or its group is ending
        proc.kill()
    proc.wait()
    return os.path.exists(out)


def png_size(path):
    r = run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path])
    w = re.search(r"pixelWidth: (\d+)", r.stdout)
    h = re.search(r"pixelHeight: (\d+)", r.stdout)
    return (int(w.group(1)), int(h.group(1))) if w and h else (0, 0)


def bmp_pixels(png, tmp):
    """Raw pixel bytes of a PNG, via sips -> BMP. None when sips fails."""
    bmp = os.path.join(tmp, "x.bmp")
    if os.path.exists(bmp):
        os.remove(bmp)
    run(["sips", "-s", "format", "bmp", png, "--out", bmp])
    try:
        data = open(bmp, "rb").read()
    except OSError:
        return None
    off = int.from_bytes(data[10:14], "little")
    w = int.from_bytes(data[18:22], "little")
    h = abs(int.from_bytes(data[22:26], "little", signed=True))
    bpp = int.from_bytes(data[28:30], "little")
    if bpp not in (24, 32) or w == 0:
        return None
    stride = ((w * bpp + 31) // 32) * 4
    step = bpp // 8
    rgb = bytearray()
    for y in range(h):
        row = data[off + y * stride: off + y * stride + w * step]
        for c in range(3):          # drop alpha, keep the three colours
            rgb += row[c::step]
    return bytes(rgb)


def difference(a_png, b_png, tmp):
    """(mean difference %, changed %) between two same-size pictures."""
    a, b = bmp_pixels(a_png, tmp), bmp_pixels(b_png, tmp)
    if not a or not b or len(a) != len(b):
        return None
    total = len(a)
    s = 0
    changed = 0
    for x, y in zip(a, b):
        d = x - y if x > y else y - x
        s += d
        if d > 24:
            changed += 1
    return round(100.0 * s / (255 * total), 2), round(100.0 * changed / total, 2)


def data_uri(path):
    with open(path, "rb") as f:
        return "data:image/png;base64," + base64.b64encode(f.read()).decode()


def number_of(title):
    m = re.match(r"\s*(\d+)\.", title or "")
    return int(m.group(1)) if m else None


def draw_board(src, number, boards_out, work, profile):
    """Draw one board cropped to the window. Returns (png or None, note)."""
    text = open(src, encoding="utf-8").read()
    templated = "{{" in text
    if templated:
        text, n = re.subn(r'<script src="\./support\.js"></script>',
                          lambda m: STAND_IN, text)
        if not n:
            text = text.replace("</head>", STAND_IN + "</head>", 1)
    page = os.path.join(work, f"board-{number:02d}.html")
    with open(page, "w", encoding="utf-8") as f:
        f.write(text)
    full = os.path.join(work, f"full-{number:02d}.png")
    if not chrome_shot("file://" + page, full, PAGE_W, PAGE_H, profile):
        return None, "Chrome made no picture"
    w, h = png_size(full)
    if w < PAGE_W or h < PAGE_H:
        return None, f"Chrome picture was {w}x{h}"
    out = os.path.join(boards_out, f"{number:02d}.png")
    r = run(["sips", "-c", str(H), str(W), "--cropOffset", str(INSET), str(INSET),
             full, "--out", out])
    if not os.path.exists(out):
        return None, "crop failed: " + r.stderr.strip()[:80]
    note = "drawn with the stand-in script" if templated else ""
    return out, note


def make_pair(board_png, app_png, out, work, profile):
    """board left, app right (or a plain 'no app picture' panel)."""
    right = (f'<img src="{data_uri(app_png)}">' if app_png else
             f'<div class="none">no app picture</div>')
    page = os.path.join(work, "pair.html")
    with open(page, "w", encoding="utf-8") as f:
        f.write(f"""<!doctype html><meta charset=utf-8><style>
body{{margin:0;background:#222;display:flex;gap:20px;font:20px -apple-system,sans-serif}}
img,.none{{width:{W}px;height:{H}px;display:block}}
.none{{background:#333;color:#e88;display:flex;align-items:center;justify-content:center}}
</style><img src="{data_uri(board_png)}">{right}""")
    chrome_shot("file://" + page, out + ".full.png", 2 * W + 20, H, profile)
    run(["sips", "-c", str(H), str(2 * W + 20), out + ".full.png", "--out", out])
    if os.path.exists(out + ".full.png"):
        os.remove(out + ".full.png")


INDEX = """<!doctype html><html><head><meta charset="utf-8"><title>Boards and the app</title>
<style>
body{margin:0;background:#15161f;color:#e6e8f6;font:14px -apple-system,sans-serif}
a{color:#8fb8ff}
h1{font-size:18px;margin:16px 20px}
.top{margin:0 20px 12px;color:#a2a7c6}
.miss{margin:0 20px 16px;padding:10px 14px;background:#2a1d22;border:1px solid #6b3a44;border-radius:8px}
.row{margin:0 20px 28px}
.row h2{font-size:15px;margin:0 0 6px;display:flex;gap:14px;align-items:baseline}
.badge{font-size:12px;padding:2px 8px;border-radius:9px;background:#2d3050}
.bad{background:#6b3a44}.ok{background:#2f5a3e}
.sides{display:flex;gap:12px;overflow-x:auto}
.cap{font-size:11px;color:#a2a7c6;margin-bottom:3px}
img{display:block;width:%(W)dpx;height:%(H)dpx;background:#000}
.none{width:%(W)dpx;height:%(H)dpx;background:#2a1d22;color:#e88;display:flex;align-items:center;justify-content:center;font-size:18px}
.ov{position:relative;width:%(W)dpx;height:%(H)dpx;margin-top:8px}
.ov img{position:absolute;left:0;top:0}
.ov .top-img{opacity:.5}
label{font-size:12px;color:#a2a7c6}
details{margin-top:6px}
</style></head><body>
<h1>Boards and the app: %(count)d boards, %(have)d with an app picture</h1>
<div class="top">Each row: the board on the left, the app on the right, both %(W)dx%(H)d points. Difference = mean pixel difference in percent; changed = share of colour values that differ by more than 24 of 255.</div>
%(missing)s
%(rows)s
<script>
document.querySelectorAll('input[type=range]').forEach(r=>{
 r.addEventListener('input',()=>{r.closest('details').querySelector('.top-img').style.opacity=r.value/100;});});
</script></body></html>"""


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--boards", required=True)
    ap.add_argument("--app", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--only", help="comma-separated board numbers")
    args = ap.parse_args()

    if not os.path.exists(CHROME):
        sys.exit("Chrome not found; set CHROME to its executable")
    meta = json.load(open(os.path.join(args.boards, "canvas.json")))["boards"]
    only = {int(x) for x in args.only.split(",")} if args.only else None
    entries = []
    for fname, b in meta.items():
        n = number_of(b.get("title"))
        if n is None:
            print(f"skip {fname}: no number in its title", file=sys.stderr)
            continue
        if only and n not in only:
            continue
        entries.append((n, b["title"], fname))
    entries.sort()

    out = os.path.abspath(args.out)
    boards_out, pairs_out = os.path.join(out, "boards"), os.path.join(out, "pairs")
    for d in (boards_out, pairs_out):
        os.makedirs(d, exist_ok=True)
    work = tempfile.mkdtemp(prefix="compare-boards-")
    profile = os.path.join(work, "profile")
    rows, missing, undrawn = [], [], []
    try:
        for n, title, fname in entries:
            src = os.path.join(args.boards, fname)
            if not os.path.exists(src):
                undrawn.append((n, title, "board file missing"))
                continue
            board_png, note = draw_board(src, n, boards_out, work, profile)
            if not board_png:
                undrawn.append((n, title, note))
                print(f"{n:02d} cannot be drawn: {note}", file=sys.stderr)
                continue
            app_png = os.path.join(args.app, f"board-{n:02d}.png")
            if not os.path.exists(app_png):
                app_png = None
                missing.append((n, title))
            else:
                aw, ah = png_size(app_png)
                if (aw, ah) != (W, H):
                    scaled = os.path.join(work, f"app-{n:02d}.png")
                    run(["sips", "-z", str(H), str(W), app_png, "--out", scaled])
                    note = (note + "; " if note else "") + f"app picture was {aw}x{ah}, scaled"
                    app_png = scaled
            diff = difference(board_png, app_png, work) if app_png else None
            make_pair(board_png, app_png, os.path.join(pairs_out, f"{n:02d}.png"), work, profile)
            print(f"{n:02d} {title}: " + ("no app picture" if not app_png else
                  f"difference {diff[0]}%" if diff else "not comparable"))
            rows.append((n, title, board_png, app_png, diff, note))

        parts = []
        for n, title, bp, ap_, diff, note in rows:
            if ap_ is None:
                badge, right = '<span class="badge bad">no app picture</span>', '<div class="none">no app picture</div>'
                over = ""
            else:
                cls = "ok" if diff and diff[0] < 2 else "bad"
                badge = (f'<span class="badge {cls}">difference {diff[0]}% , changed {diff[1]}%</span>'
                         if diff else '<span class="badge bad">not comparable</span>')
                right = f'<img src="{data_uri(ap_)}">'
                over = (f'<details><summary>overlay</summary><label>app over board '
                        f'<input type="range" min="0" max="100" value="50"></label>'
                        f'<div class="ov"><img src="{data_uri(bp)}"><img class="top-img" src="{data_uri(ap_)}"></div></details>')
            if note:
                badge += f' <span class="badge">{html.escape(note)}</span>'
            parts.append(
                f'<div class="row" id="b{n}"><h2>{html.escape(title)} {badge}</h2>'
                f'<div class="sides"><div><div class="cap">board</div><img src="{data_uri(bp)}"></div>'
                f'<div><div class="cap">app</div>{right}</div></div>{over}</div>')
        for n, title, why in undrawn:
            parts.append(f'<div class="row"><h2>{html.escape(title)} '
                         f'<span class="badge bad">board not drawn: {html.escape(why)}</span></h2></div>')
        lines = [f'<li><a href="#b{n}">{html.escape(t)}</a></li>' for n, t in missing]
        miss_html = (f'<div class="miss"><b>{len(missing)} boards with no app picture</b><ul>'
                     + "".join(lines) + "</ul></div>") if missing else ""
        page = INDEX % dict(W=W, H=H, count=len(entries),
                            have=len(rows) - len(missing), missing=miss_html,
                            rows="\n".join(parts))
        with open(os.path.join(out, "index.html"), "w", encoding="utf-8") as f:
            f.write(page)
        print(f"wrote {os.path.join(out, 'index.html')}: {len(rows)} drawn, "
              f"{len(missing)} without app picture, {len(undrawn)} not drawn")
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
