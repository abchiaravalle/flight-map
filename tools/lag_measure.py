#!/usr/bin/env python3
"""lag_measure.py <video> <out_prefix>: per frame, centroid of pure-cyan pixels (the marker plane, drawn by the app)
vs the reference MapKit draws at the same coordinate: a hollow pure-yellow ring annotation (preferred, never hidden
under the plane) or the magenta circle overlay. The distance between them, in
points (pixels / 3 on a 3x iPhone), is how far planes trail the map in that frame. Also reports how fast the map was
moving (ring speed) so still frames and moving frames are scored separately."""
import json, subprocess, sys, os
import numpy as np
from PIL import Image

video, prefix = sys.argv[1], sys.argv[2]
SCALE = 3.0
probe = json.loads(subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height", "-of", "json", video], capture_output=True, text=True).stdout)
W, H = probe["streams"][0]["width"], probe["streams"][0]["height"]
# Downscale 2x for speed (still sub-point accurate on centroids).
w, h = W // 2, H // 2
proc = subprocess.Popen(["ffmpeg", "-v", "quiet", "-i", video, "-vf", f"scale={w}:{h}", "-fps_mode", "passthrough",
                         "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE)
# frame timestamps
ts = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "frame=pts_time", "-of", "csv=p=0", video],
                    capture_output=True, text=True).stdout.split()
ts = [float(t.strip(",")) for t in ts if t.strip(",").strip()]
rows = []
size = w * h * 3
i = 0
worst = (0, None)
while True:
    buf = proc.stdout.read(size)
    if len(buf) < size: break
    f = np.frombuffer(buf, np.uint8).reshape(h, w, 3).astype(np.int16)
    r, g, b = f[..., 0], f[..., 1], f[..., 2]
    # Pure cyan only: every altitude color has green <= 229, so g/b > 232 can only be the marker.
    cyan = (r < 45) & (g > 232) & (b > 232)
    mag = (r > 215) & (g < 60) & (b > 215)
    yel = (r > 235) & (g > 235) & (b < 40)
    t = ts[i] if i < len(ts) else i / 60
    ref = yel if yel.sum() >= 60 else mag
    if cyan.sum() >= 15 and ref.sum() >= 30:
        rp = np.argwhere(ref)
        # A ring cut off by the screen edge has a shifted centroid: skip those frames (not lag).
        margin = 3
        if rp[:, 1].min() <= margin or rp[:, 0].min() <= margin or rp[:, 1].max() >= w - 1 - margin or rp[:, 0].max() >= h - 1 - margin:
            i += 1; continue
        my, mx = rp.mean(0)
        pts = np.argwhere(cyan)
        # keep cyan pixels within 40 px (half-scale) of the densest cyan point = the marker plane itself
        med = np.median(pts, axis=0)
        near = pts[np.hypot(pts[:, 0] - med[0], pts[:, 1] - med[1]) < 40]
        if len(near) < 15:
            i += 1; continue
        cy, cx = near.mean(0)
        d = float(np.hypot(cx - mx, cy - my)) * 2 / SCALE   # points
        row = {"t": round(t, 4), "lag_pt": round(d, 2), "ring": [float(mx) * 2 / SCALE, float(my) * 2 / SCALE]}
        row["ref"] = "yellow" if ref is yel else "magenta"
        rows.append(row)
        if d > worst[0]: worst = (d, f.astype(np.uint8).copy())
    i += 1
proc.wait()
# map speed from ring motion between frames
for a, b2 in zip(rows, rows[1:]):
    dt = b2["t"] - a["t"]
    b2["speed_pt_s"] = round(float(np.hypot(b2["ring"][0] - a["ring"][0], b2["ring"][1] - a["ring"][1]) / dt), 1) if dt > 0 else 0
moving = [r for r in rows if r.get("speed_pt_s", 0) > 40]
still = [r for r in rows if r.get("speed_pt_s", 0) <= 5]
def stats(xs):
    if not xs: return None
    v = np.array([x["lag_pt"] for x in xs])
    return {"frames": len(v), "median_pt": round(float(np.median(v)), 2), "p95_pt": round(float(np.percentile(v, 95)), 2),
            "max_pt": round(float(v.max()), 2), "over_3pt": int((v > 3).sum()), "over_10pt": int((v > 10).sum())}
def ann_stats(xs):
    v = np.array([x["ann_lag_pt"] for x in xs if "ann_lag_pt" in x])
    if not len(v): return None
    return {"frames": len(v), "median_pt": round(float(np.median(v)), 2), "p95_pt": round(float(np.percentile(v, 95)), 2), "max_pt": round(float(v.max()), 2)}
summary = {"video": os.path.basename(video), "frames_total": i, "frames_measured": len(rows),
           "moving": stats(moving), "still": stats(still),
           "reference": {"yellow": sum(1 for r in rows if r.get("ref") == "yellow"), "magenta": sum(1 for r in rows if r.get("ref") == "magenta")}}
json.dump({"summary": summary, "rows": rows}, open(prefix + ".json", "w"))
if worst[1] is not None:
    Image.fromarray(worst[1]).save(prefix + "_worst.png")
print(json.dumps(summary, indent=1))
