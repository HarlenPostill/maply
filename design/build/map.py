# Draws the routing base map (Hyde Park, Sydney, simplified) in the light Apple Maps style.
# Screens draw routes, pins and callouts on top as editable layers, so this holds streets only.
# "Base" coordinates are the full-screen view (402x874 phone): Elizabeth St x≈138, College St x≈303.
# The canvas extends OX/OY beyond that on every side so screens can zoom out behind a sheet.
# Usage: python3 design/build/map.py   -> design/assets/map-hyde-park.png (canvas at 3x)
import pathlib, subprocess

OX, OY = 300, 220          # base origin inside the canvas (mirrored in lib.mjs MAP)
W, H = 1000, 1300          # canvas size in points
OUT = pathlib.Path(__file__).resolve().parents[1] / "assets"
OUT.mkdir(exist_ok=True)

LAND, BLOCK, PARK, WATER = "#F4F1EA", "#E9E5DC", "#CFE6B8", "#AFD5F2"
ROAD, ROAD_EDGE, MAJOR, MAJOR_EDGE = "#FFFFFF", "#DDD8CE", "#FFF1BF", "#E6D08A"
LABEL = "#6E6A62"

# (x at top, x at bottom, width, major, name, label y) in base coords
NS = [(-290, -300, 12, False, "York St", 380), (-180, -188, 16, True, "George St", 560),
      (-70, -76, 12, False, "Pitt St", 380), (48, 40, 12, False, "Castlereagh St", 560),
      (140, 132, 16, True, "Elizabeth St", 560), (300, 306, 16, True, "College St", 300),
      (392, 398, 12, False, "Riley St", 700), (490, 496, 12, False, "Crown St", 380),
      (600, 606, 14, True, "Bourke St", 560)]
# (y at left, y at right, width, major, name, label x)
EW = [(-118, -126, 12, False, "King St", 60), (120, 104, 14, True, "Prince Albert Rd", 200),
      (300, 296, 12, False, "Market St", 70), (470, 470, 14, False, "Park St", 200),
      (640, 650, 12, False, "Bathurst St", 70), (790, 800, 16, True, "Liverpool St", 240),
      (960, 968, 12, False, "Goulburn St", 70)]
X0, X1, Y0, Y1 = -OX, W - OX, -OY, H - OY

def at_y(s, y):  # x of a north-south street at base y
    t = (y - Y0) / (Y1 - Y0)
    return s[0] + (s[1] - s[0]) * t
def at_x(s, x):
    t = (x - X0) / (X1 - X0)
    return s[0] + (s[1] - s[0]) * t

svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="{X0} {Y0} {W} {H}">',
       f'<rect x="{X0}" y="{Y0}" width="{W}" height="{H}" fill="{LAND}"/>']
# blocks: every cell between neighbouring streets, except Hyde Park
xs = [X0 - 40] + [(a + b) / 2 for a, b, *_ in NS] + [X1 + 40]
ys = [Y0 - 40] + [(a + b) / 2 for a, b, *_ in EW] + [Y1 + 40]
for i in range(len(xs) - 1):
    for j in range(len(ys) - 1):
        x, y = xs[i] + 13, ys[j] + 13
        w, h = xs[i + 1] - xs[i] - 26, ys[j + 1] - ys[j] - 26
        cx, cy = x + w / 2, y + h / 2
        if 140 < cx < 300 and 112 < cy < 795:
            continue
        # split long blocks with a lane so the grid reads as a city
        if h > 200:
            svg.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h/2-4}" rx="3" fill="{BLOCK}"/>')
            svg.append(f'<rect x="{x}" y="{y+h/2+4}" width="{w}" height="{h/2-4}" rx="3" fill="{BLOCK}"/>')
        else:
            svg.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="3" fill="{BLOCK}"/>')
# Hyde Park, north and south halves; Archibald Fountain; Pool of Remembrance
svg.append(f'<rect x="150" y="124" width="142" height="334" rx="6" fill="{PARK}"/>')
svg.append(f'<rect x="150" y="482" width="144" height="300" rx="6" fill="{PARK}"/>')
svg.append(f'<rect x="508" y="-108" width="80" height="96" rx="6" fill="{PARK}"/>')  # small park
svg.append(f'<circle cx="220" cy="210" r="16" fill="{WATER}"/>')
svg.append(f'<rect x="200" y="600" width="40" height="60" rx="4" fill="{WATER}"/>')
for d in ["M150 140 L290 290", "M290 140 L150 290", "M220 120 L220 460",
          "M150 490 L290 780", "M220 480 L220 790", "M290 500 L150 640"]:
    svg.append(f'<path d="{d}" stroke="#F7F4E8" stroke-width="3.5" fill="none" stroke-linecap="round"/>')
lines = [((a, Y0 - 20), (b, Y1 + 20), w, m) for a, b, w, m, *_ in NS] + \
        [((X0 - 20, a), (X1 + 20, b), w, m) for a, b, w, m, *_ in EW]
for pass_ in (0, 1):
    for (p, q, w, major) in lines:
        col = (MAJOR_EDGE if major else ROAD_EDGE) if pass_ == 0 else (MAJOR if major else ROAD)
        svg.append(f'<line x1="{p[0]}" y1="{p[1]}" x2="{q[0]}" y2="{q[1]}" stroke="{col}" '
                   f'stroke-width="{w + (2 if pass_ == 0 else 0)}" stroke-linecap="round"/>')
def text(x, y, s, rot=False, size=7.5, col=LABEL, weight=600):
    r = f' transform="rotate(-90 {x} {y})"' if rot else ""
    return (f'<text x="{x}" y="{y + 3}" font-family="Helvetica" font-size="{size}" font-weight="{weight}" '
            f'fill="{col}" text-anchor="middle" letter-spacing="0.3"{r}>{s}</text>')
for s in NS:
    svg.append(text(at_y(s, s[5]) - 1, s[5], s[4].upper(), rot=True))
for s in EW:
    svg.append(text(s[5], at_x(s, s[5]) - 9, s[4].upper()))
svg.append(text(221, 372, "Hyde Park", size=9, col="#4F7A3A", weight=700))
svg.append(text(221, 690, "Hyde Park South", size=8, col="#4F7A3A", weight=700))
svg.append('</svg>')

html = OUT / "map.html"
html.write_text('<html><body style="margin:0">' + "\n".join(svg) + "</body></html>")
# Chrome draws stroke widths and rotated text that ImageMagick's SVG renderer drops
subprocess.run(["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "--headless=new", "--disable-gpu",
                "--hide-scrollbars", "--force-device-scale-factor=3", f"--window-size={W},{H}",
                f"--screenshot={OUT / 'map-hyde-park.png'}", html.as_uri()], check=True, capture_output=True)
html.unlink()
(OUT / "map-hyde-park.svg").unlink(missing_ok=True)
print(OUT / "map-hyde-park.png")
