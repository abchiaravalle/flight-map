#!/usr/bin/env python3
"""Draw the 1024px app icon (no text): deep night-blue sky, faint radar rings with a soft sweep, and a glossy white
jet heading up-right with an altitude-colored trail flowing out of its tail. Drawn at 4x and scaled down so every
edge is smooth. Pillow via uv. Out: Sources/Assets.xcassets/AppIcon.appiconset/icon-1024.png (+ Mac sizes)."""
import math, os
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = 1024
K = 4                      # supersample
W = S * K
def P(x, y): return (x * K, y * K)

base = Image.new("RGB", (W, W))
d = ImageDraw.Draw(base)
top, bot = (20, 38, 74), (5, 9, 22)
for y in range(W):
    t = y / W
    d.line([(0, y), (W, y)], fill=tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)))
img = base.convert("RGBA")

cx, cy = 512, 520
# radar rings
rings = Image.new("RGBA", (W, W), (0, 0, 0, 0))
rd = ImageDraw.Draw(rings)
for r, a in [(440, 30), (310, 40), (180, 52)]:
    rd.ellipse([*P(cx - r, cy - r), *P(cx + r, cy + r)], outline=(150, 195, 255, a), width=5 * K)
img = Image.alpha_composite(img, rings)
# soft sweep: fades in toward the leading edge, leading edge itself softened
sweep = Image.new("RGBA", (W, W), (0, 0, 0, 0))
sd = ImageDraw.Draw(sweep)
n = 70
for i in range(n):
    a0 = -160 + i * 1.0
    sd.pieslice([*P(cx - 440, cy - 440), *P(cx + 440, cy + 440)], a0, a0 + 1.1, fill=(90, 170, 255, int(1 + (i / n) ** 2 * 70)))
sweep = sweep.filter(ImageFilter.GaussianBlur(10 * K))
img = Image.alpha_composite(img, sweep)

# plane geometry (same silhouette as the app's jet), center + rotation
px, py, sc = 610, 430, 255
ang = math.radians(45)                      # nose toward the top-right
ca, sa = math.cos(ang), math.sin(ang)
def T(x, y):                                # plane-local (-1..1, nose = -y) -> icon px
    return (px + sc * (x * ca - y * sa), py + sc * (x * sa + y * ca))
tail_end = T(0, 0.95)

# trail: smooth curve ending exactly at the tail, coral (low) -> violet (high)
stops = [(1.00, 0.42, 0.36), (1.00, 0.80, 0.20), (0.20, 0.86, 0.70), (0.26, 0.70, 1.00), (0.66, 0.50, 1.00)]
def pal(t):
    t = max(0, min(1, t)) * (len(stops) - 1)
    i = min(int(t), len(stops) - 2); f = t - i
    return tuple(int(255 * (stops[i][k] + (stops[i + 1][k] - stops[i][k]) * f)) for k in range(3))
start = (150, 900)
ctrl = (250, 600)
pts = []
N = 400
for i in range(N + 1):
    t = i / N
    x = (1 - t) ** 2 * start[0] + 2 * (1 - t) * t * ctrl[0] + t * t * tail_end[0]
    y = (1 - t) ** 2 * start[1] + 2 * (1 - t) * t * ctrl[1] + t * t * tail_end[1]
    pts.append((x, y, t))
trail = Image.new("RGBA", (W, W), (0, 0, 0, 0))
td = ImageDraw.Draw(trail)
for x, y, t in pts:                         # overlapping discs = perfectly round, no seams
    r = (5 + 11 * t) * K
    c = pal(t)
    td.ellipse([x * K - r, y * K - r, x * K + r, y * K + r], fill=c + (int(70 + 185 * t),))
img = Image.alpha_composite(img, trail.filter(ImageFilter.GaussianBlur(16 * K)))
img = Image.alpha_composite(img, trail)

# plane
def polys():
    wing = [(0.09, -0.22), (0.98, 0.24), (0.98, 0.37), (0.09, 0.15)]
    tail = [(0.07, 0.62), (0.44, 0.85), (0.44, 0.95), (0.07, 0.84)]
    return [wing, [(-x, y) for x, y in wing], tail, [(-x, y) for x, y in tail]]
def draw_plane(dr, fill, dx=0, dy=0):
    for poly in polys():
        dr.polygon([P(*(lambda q: (q[0] + dx, q[1] + dy))(T(x, y))) for x, y in poly], fill=fill)
    # fuselage: a capsule from tail to nose
    steps = 60
    for i in range(steps + 1):
        yy = 0.92 - i * (1.86 / steps)
        w = 0.105 if yy > -0.7 else 0.105 * math.sqrt(max(0.02, 1 - ((-0.7 - yy) / 0.26) ** 2))
        x0, y0 = T(0, yy)
        r = w * sc
        dr.ellipse([*P(x0 + dx - r, y0 + dy - r), *P(x0 + dx + r, y0 + dy + r)], fill=fill)
    # engines under the wings
    for ex in (0.36, -0.36):
        for j in range(12):
            x0, y0 = T(ex, -0.06 + j * 0.02)
            r = 0.062 * sc
            dr.ellipse([*P(x0 + dx - r, y0 + dy - r), *P(x0 + dx + r, y0 + dy + r)], fill=fill)

shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
draw_plane(ImageDraw.Draw(shadow), (0, 0, 0, 160), dx=16, dy=24)
img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(18 * K)))

plane = Image.new("RGBA", (W, W), (0, 0, 0, 0))
draw_plane(ImageDraw.Draw(plane), (255, 255, 255, 255))
mask = plane.split()[3]
# body color: bright white top-left fading to a cool pale blue bottom-right (lit from the top-left)
grad = Image.new("RGBA", (W, W))
gd = ImageDraw.Draw(grad)
for i in range(0, 2 * W, 2):
    t = min(1, max(0, (i / K - 700) / 700))
    c = (int(250 - 40 * t), int(252 - 30 * t), 255, 255)
    gd.line([(i, 0), (0, i)], fill=c, width=3)
body = Image.new("RGBA", (W, W), (0, 0, 0, 0))
body.paste(grad, (0, 0), mask)
img = Image.alpha_composite(img, body)

out_img = img.resize((S, S), Image.Resampling.LANCZOS).convert("RGB")
out = os.path.join(ROOT, "Sources/Assets.xcassets/AppIcon.appiconset")
os.makedirs(out, exist_ok=True)
out_img.save(os.path.join(out, "icon-1024.png"))
for s in [16, 32, 64, 128, 256, 512]:
    out_img.resize((s, s), Image.Resampling.LANCZOS).save(os.path.join(out, f"mac-{s}.png"))
print("wrote", out)
