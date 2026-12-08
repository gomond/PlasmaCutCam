#!/usr/bin/env python3
"""Generates sample DXF/SVG drawings in Samples/ for testing PlasmaCutCam."""
import math, os, sys

out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "Samples")
os.makedirs(out, exist_ok=True)


class DXF:
    def __init__(self, insunits=4):
        self.e = []
        self.insunits = insunits

    def line(self, a, b, layer="0"):
        self.e += ["0", "LINE", "8", layer, "10", a[0], "20", a[1], "30", 0, "11", b[0], "21", b[1], "31", 0]

    def arc(self, c, r, a0, a1, layer="0"):
        self.e += ["0", "ARC", "8", layer, "10", c[0], "20", c[1], "30", 0, "40", r, "50", a0, "51", a1]

    def circle(self, c, r, layer="0"):
        self.e += ["0", "CIRCLE", "8", layer, "10", c[0], "20", c[1], "30", 0, "40", r]

    def lwpoly(self, pts, closed=True, layer="0"):
        """pts: list of (x, y, bulge)"""
        self.e += ["0", "LWPOLYLINE", "8", layer, "90", len(pts), "70", 1 if closed else 0]
        for p in pts:
            self.e += ["10", p[0], "20", p[1]]
            if len(p) > 2 and p[2]:
                self.e += ["42", p[2]]

    def save(self, path):
        lines = ["0", "SECTION", "2", "HEADER", "9", "$INSUNITS", "70", self.insunits, "0", "ENDSEC",
                 "0", "SECTION", "2", "ENTITIES"] + self.e + ["0", "ENDSEC", "0", "EOF"]
        with open(path, "w") as f:
            f.write("\n".join(str(x) for x in lines) + "\n")


# 1. Bracket: loose LINE/ARC outline with rounded corners, holes, a slot, plus an etch line.
d = DXF()
W, H, R = 160.0, 90.0, 10.0
d.line((R, 0), (W - R, 0)); d.arc((W - R, R), R, 270, 360)
d.line((W, R), (W, H - R)); d.arc((W - R, H - R), R, 0, 90)
d.line((W - R, H), (60, H))
# notch
d.line((60, H), (60, 60)); d.line((60, 60), (30, 60)); d.line((30, 60), (30, H))
d.line((30, H), (R, H)); d.arc((R, H - R), R, 90, 180)
d.line((0, H - R), (0, R)); d.arc((R, R), R, 180, 270)
for x in (20, 140):
    d.circle((x, 20), 4.25)
d.circle((140, 70), 4.25)
d.circle((100, 45), 15)
# slot as lwpolyline with bulges
d.lwpoly([(70, 15, 0), (110, 15, 1), (110, 27, 0), (70, 27, 1)])
d.circle((45, 30), 1.0)  # tiny hole – smaller than kerf
d.line((10, 40), (25, 40), layer="ETCH"); d.line((17.5, 33), (17.5, 47), layer="ETCH")
d.save(os.path.join(out, "bracket.dxf"))

# 2. Flange in inches with bolt circle
d = DXF(insunits=1)
d.circle((0, 0), 3.0)
d.circle((0, 0), 1.25)
for k in range(6):
    a = math.radians(k * 60)
    d.circle((2.25 * math.cos(a), 2.25 * math.sin(a)), 0.21)
d.save(os.path.join(out, "flange_inch.dxf"))

# 3. Gear-ish star with sharp inside corners (tests offset trimming)
d = DXF()
pts = []
n = 12
for k in range(2 * n):
    r = 50 if k % 2 == 0 else 38
    a = math.pi * k / n
    pts.append((60 + r * math.cos(a), 60 + r * math.sin(a), 0))
d.lwpoly(pts)
d.circle((60, 60), 12)
d.save(os.path.join(out, "star.dxf"))

# 4. SVG with a rounded rect, circle hole and a path with curves
svg = """<svg xmlns="http://www.w3.org/2000/svg" width="120mm" height="80mm" viewBox="0 0 120 80">
  <g id="outline">
    <rect x="5" y="5" width="110" height="70" rx="8"/>
  </g>
  <circle cx="30" cy="40" r="10"/>
  <path d="M 60 25 C 80 10, 100 30, 95 45 S 70 70, 60 55 Z"/>
</svg>
"""
with open(os.path.join(out, "plate.svg"), "w") as f:
    f.write(svg)
print("samples written to", os.path.abspath(out))
