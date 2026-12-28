#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The « Hydra » image effect against Hydra itself: the same codes, at the same instants, pixel by pixel.

    OBJEKAT_EXTENSIONS_DIR=<a folder holding a link to scripts/hydra> \
        objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/h.sock
    ./compare_hydra_reference.py /tmp/h.sock /path/to/scratch /path/to/hydra-synth.js

`hydra-synth.js` is the published bundle (https://unpkg.com/hydra-synth/dist/hydra-synth.js, 1.4.0). It runs in a
headless Chrome, ticked by hand at 60 frames a second, never in Objekat. The films are those of
make_mosh_fixtures.swift. A last argument, a JSON list of codes, compares those instead. Exit: 0 if every code matches, 1 otherwise.
"""
import base64, json, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 4:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH, BUNDLE = sys.argv[1], os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
OUT, FX = os.path.join(SCRATCH, "hydra_ref"), os.path.join(SCRATCH, "mosh_fx")
os.makedirs(OUT, exist_ok=True); os.makedirs(FX, exist_ok=True)
if not os.path.exists(os.path.join(FX, "slide.mov")):
    exe = os.path.join(SCRATCH, "gen_mosh")
    subprocess.run(["swiftc", "-O", os.path.join(HERE, "make_mosh_fixtures.swift"), "-o", exe], check=True)
    subprocess.run([exe, FX], check=True)
W, H, FRAME = 320, 180, 60            # compared after 60 frames: t = 1 s
K = Checker()

SRC = ["noise(5,.2)", "voronoi(6,.4,.3)", "osc(20,.1,1.2)", "shape(5,.4,.05)", "gradient(.5)", "solid(.2,.5,.8,1)",
       "src(s0)"]
COORD = ["rotate(.6,.1)", "scale(1.7,.8,1.2)", "pixelate(17,9)", "repeat(3,2,.3,.1)", "repeatX(3,.2)", "repeatY(3,.2)",
         "kaleid(5)", "scroll(.2,.1,.05,.02)", "scrollX(.3,.1)", "scrollY(.3,.1)"]
# `sum` is left out: it does not compile in WebGL as a link of a chain.
COLOR = ["posterize(4,.6)", "shift(.3,.1,.2)", "invert(.7)", "contrast(1.8)", "brightness(.2)", "luma(.4,.2)",
         "thresh(.5,.1)", "color(.9,-.5,1.2)", "saturate(2.2)", "hue(.3)", "colorama(.02)",
         "r(.8,.1)", "g(.8,.1)", "b(.8,.1)", "a(.8,.1)"]
MIX = ["add(%s,.6)", "sub(%s,.6)", "layer(%s.luma(.5))", "blend(%s,.4)", "mult(%s,.7)", "diff(%s)", "mask(%s)"]
MOD = ["modulate(%s,.2)", "modulateRepeat(%s,3,2,.4,.3)", "modulateRepeatX(%s,3,.4)", "modulateRepeatY(%s,3,.4)",
       "modulateKaleid(%s,5)", "modulateScrollX(%s,.4,.1)", "modulateScrollY(%s,.4,.1)", "modulateScale(%s,1.3,.8)",
       "modulatePixelate(%s,12,5)", "modulateRotate(%s,.8,.1)", "modulateHue(%s,3)"]
CODES = [s + ".out()" for s in SRC]
CODES += ["src(s0).%s.out()" % c for c in COORD + COLOR]
CODES += ["src(s0).%s.out()" % (c % "osc(9,.1,1)") for c in MIX + MOD]
CODES += [
    "osc([5,10,30].fast(2).smooth(), .1, () => Math.sin(time)).out()",
    "shape([3,4,7],.3).rotate(() => time*.4).out()",
    "noise(4).out(o1); osc(12).modulate(src(s0),.1).out(o0); render(o1)",
    "src(o0).scale(1.02).blend(shape(4,.4), .1).out()",
    "src(o0).modulate(noise(3), .01).blend(osc(8,.1,1), .05).out()",
    "osc(10).out(o1); src(o1).rotate(.3).diff(src(o2)).out(o0); src(o0).scale(.9).out(o2)",
]

if len(sys.argv) > 4: CODES = json.loads(sys.argv[4])

PAGE = """<html><body><canvas id=c width=%d height=%d></canvas><img id=i src="data:image/png;base64,%s">
<script src="file://%s"></script><script>
window.onload = () => {
  const canvas = document.getElementById('c'), out = []
  for (const code of %s) {
    const fresh = document.createElement('canvas'); fresh.width = %d; fresh.height = %d
    const h = new Hydra({canvas: fresh, autoLoop: false, detectAudio: false, enableStreamCapture: false, precision: 'highp', makeGlobal: true})
    window.bpm = 120
    s0.init({src: document.getElementById('i')})
    try { (0, eval)(code) } catch (e) { out.push('ERR ' + e); continue }
    h.tick(0)
    for (let i = 0; i < %d; i++) h.tick(1000 / 60)
    // The raw pixels: a PNG of a transparent canvas would divide them by their alpha.
    const gl = h.regl._gl, w = fresh.width, k = fresh.height, raw = new Uint8Array(w * k * 4)
    gl.readPixels(0, 0, w, k, gl.RGBA, gl.UNSIGNED_BYTE, raw)
    const flat = document.createElement('canvas'); flat.width = w; flat.height = k
    const img = flat.getContext('2d').createImageData(w, k)
    for (let y = 0; y < k; y++) for (let x = 0; x < w; x++) for (let c = 0; c < 4; c++)
      img.data[(y * w + x) * 4 + c] = c == 3 ? 255 : raw[((k - 1 - y) * w + x) * 4 + c]
    flat.getContext('2d').putImageData(img, 0, 0)
    out.push(flat.toDataURL('image/png'))
    h.regl.destroy()
  }
  const p = document.createElement('pre'); p.id = 'out'; p.textContent = JSON.stringify(out); document.body.appendChild(p)
}
</script></body></html>"""


def reference(codes, picture, n):
    page = os.path.join(OUT, "page%d.html" % n)
    with open(page, "w") as fh:
        fh.write(PAGE % (W, H, base64.b64encode(open(picture, "rb").read()).decode(), BUNDLE, json.dumps(codes), W, H, FRAME))
    r = subprocess.run([CHROME, "--headless=new", "--no-first-run", "--disable-extensions", "--allow-file-access-from-files",
                        "--user-data-dir=" + os.path.join(OUT, "chrome%d" % n), "--force-color-profile=srgb",
                        "--virtual-time-budget=20000", "--dump-dom", "file://" + page],
                       capture_output=True, text=True, timeout=120)
    m = re.search(r'<pre id="out">(.*?)</pre>', r.stdout, re.S)
    if not m: raise RuntimeError("Chrome gave nothing: " + r.stderr[-600:])
    return json.loads(m.group(1).replace("&gt;", ">").replace("&lt;", "<").replace("&amp;", "&"))


def pixels(path):
    import numpy as np
    w, h, b, rows = read_png(path)
    x = np.frombuffer(b"".join(bytes(r) for r in rows), dtype=np.uint8).reshape(h, w, b).astype(float)
    if b == 4: x = np.floor(x[:, :, :3] * x[:, :, 3:] / 255 + .5)      # over black, as both show it
    return x


with ObjekatClient(SOCK) as c:
    import numpy as np
    new_saved_project(c, os.path.join(SCRATCH, "hydra_ref_proj"))
    c.send("video.import", {"path": os.path.join(FX, "slide.mov"), "lane": 0, "start": 0})
    pic = pictures(state_flat(c))[0]["id"]
    # The film is held on one frame for the comparison: Hydra is given a still.
    still = os.path.join(OUT, "s0.png")
    c.send("video.render_frame", {"time": FRAME / 60.0, "path": still, "width": W, "height": H})
    # A source is laid over the picture: a black one stands for the page behind Hydra's canvas.
    black = c.send("video.effect.add", {"id": pic, "kind": "hydra", "code": "solid(0,0,0,1).out()"})["effect"]
    fx = c.send("video.effect.add", {"id": pic, "kind": "hydra"})["effect"]
    with ThreadPoolExecutor(3) as pool:
        refs = sum(pool.map(lambda n: reference(CODES[n:n + 20], still, n), range(0, len(CODES), 20)), [])
    for i, (code, ref) in enumerate(zip(CODES, refs)):
        if ref.startswith("ERR"):
            K.check(code, False, ref); continue
        a, b = os.path.join(OUT, "%02d_hydra.png" % i), os.path.join(OUT, "%02d_objekat.png" % i)
        with open(a, "wb") as fh: fh.write(base64.b64decode(ref.split(",")[1]))
        r = c.send("video.effect.set", {"id": pic, "effect": fx, "code": code})
        c.send("video.effect.set", {"id": pic, "effect": black, "enabled": "s0" not in code})
        e = r["effects"][1]
        if e.get("error"):
            K.check(code, False, e["error"]); continue
        c.send("video.render_frame", {"time": FRAME / 60.0, "path": b, "width": W, "height": H})
        x, y = pixels(a), pixels(b)
        d = np.abs(x - y).max(axis=2)
        far = float((d > 4).mean())
        K.check("%-70s mean %.2f  far %.2f%%" % (code[:70], np.abs(x - y).mean(), far * 100), far < 0.01, b)
sys.exit(K.finish())
