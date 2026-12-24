#!/usr/bin/env python3
"""Generate a super-crisp Apple-grade macOS AppIcon.icns for GPT分流助手.app."""
import math
import pathlib
import shutil
import subprocess
from PIL import Image, ImageDraw, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent
RES = ROOT / "resources"
ICONSET = RES / "AppIcon.iconset"
FINAL = 1024
S = 2048  # 2x supersampling for silky anti-aliased curves

def rounded_mask(size, radius):
    mask = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(mask)
    pad = int(size * 0.085)
    d.rounded_rectangle((pad, pad, size - pad, size - pad), radius=radius, fill=255)
    return mask, pad

def make_gradient(size):
    # Compute at 512 then upscale smoothly for speed + silky smoothness
    g = 512
    img = Image.new("RGBA", (g, g), (0, 0, 0, 255))
    px = img.load()
    c1 = (10, 17, 33)
    c2 = (12, 46, 68)
    c3 = (8, 98, 92)
    for y in range(g):
        fy = y / (g - 1)
        for x in range(g):
            fx = x / (g - 1)
            t = 0.56 * fx + 0.44 * fy
            if t < 0.52:
                u = t / 0.52
                r = int(c1[0] + (c2[0] - c1[0]) * u)
                gch = int(c1[1] + (c2[1] - c1[1]) * u)
                b = int(c1[2] + (c2[2] - c1[2]) * u)
            else:
                u = (t - 0.52) / 0.48
                r = int(c2[0] + (c3[0] - c2[0]) * u)
                gch = int(c2[1] + (c3[1] - c2[1]) * u)
                b = int(c2[2] + (c3[2] - c2[2]) * u)
            px[x, y] = (r, gch, b, 255)
    return img.resize((size, size), Image.Resampling.BICUBIC)

def draw_glow_circle(base, cx, cy, radius, color, alpha, blur):
    layer = Image.new("RGBA", base.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=(*color, alpha))
    layer = layer.filter(ImageFilter.GaussianBlur(blur))
    base.alpha_composite(layer)

def bezier_pts(p0, p1, p2, p3, steps=160):
    pts = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        x = u**3 * p0[0] + 3*u**2*t * p1[0] + 3*u*t**2 * p2[0] + t**3 * p3[0]
        y = u**3 * p0[1] + 3*u**2*t * p1[1] + 3*u*t**2 * p2[1] + t**3 * p3[1]
        pts.append((x, y))
    return pts

def draw_smooth_ribbon(draw, pts, width, fill):
    """Stroke a polyline as a swept smooth polygon + round end caps (zero notches)."""
    half = width / 2.0
    left = []
    right = []
    n = len(pts)
    for i, (x, y) in enumerate(pts):
        p_prev = pts[max(0, i - 1)]
        p_next = pts[min(n - 1, i + 1)]
        dx = p_next[0] - p_prev[0]
        dy = p_next[1] - p_prev[1]
        length = math.hypot(dx, dy) or 1.0
        nx = -dy / length
        ny = dx / length
        left.append((x + nx * half, y + ny * half))
        right.append((x - nx * half, y - ny * half))
    poly = left + right[::-1]
    draw.polygon(poly, fill=fill)
    for ex, ey in (pts[0], pts[-1]):
        draw.ellipse((ex - half, ey - half, ex + half, ey + half), fill=fill)

def draw_rounded_hex(draw, cx, cy, r, corner_r, fill, outline=None, outline_w=0):
    # Approximate rounded hexagon via sampling arc corners
    def hex_poly(rad, cr):
        verts = []
        for i in range(6):
            ang = math.radians(-90 + i * 60)
            verts.append((cx + rad * math.cos(ang), cy + rad * math.sin(ang)))
        out = []
        for i in range(6):
            p_prev = verts[(i - 1) % 6]
            p_curr = verts[i]
            p_next = verts[(i + 1) % 6]
            v1 = (p_prev[0] - p_curr[0], p_prev[1] - p_curr[1])
            v2 = (p_next[0] - p_curr[0], p_next[1] - p_curr[1])
            l1 = math.hypot(*v1)
            l2 = math.hypot(*v2)
            a = (p_curr[0] + v1[0] / l1 * cr, p_curr[1] + v1[1] / l1 * cr)
            b = (p_curr[0] + v2[0] / l2 * cr, p_curr[1] + v2[1] / l2 * cr)
            for k in range(13):
                t = k / 12.0
                u = 1 - t
                qx = u*u*a[0] + 2*u*t*p_curr[0] + t*t*b[0]
                qy = u*u*a[1] + 2*u*t*p_curr[1] + t*t*b[1]
                out.append((qx, qy))
        return out

    if outline and outline_w > 0:
        draw.polygon(hex_poly(r, corner_r), fill=outline)
        draw.polygon(hex_poly(r - outline_w, max(corner_r - outline_w * 0.5, 4)), fill=fill)
    else:
        draw.polygon(hex_poly(r, corner_r), fill=fill)

def draw_rounded_arrow(draw, tip_x, tip_y, base_x, half_h, fill):
    # Clean balanced arrowhead with subtle curve notch
    pts = [
        (tip_x, tip_y),
        (base_x, tip_y - half_h),
        (base_x + (tip_x - base_x) * 0.14, tip_y),
        (base_x, tip_y + half_h),
    ]
    draw.polygon(pts, fill=fill)

def draw_icon():
    grad = make_gradient(S)

    # Ambient radial glow orbs
    draw_glow_circle(grad, 660, 560, 440, (16, 185, 129), 95, 190)
    draw_glow_circle(grad, 1460, 1420, 460, (56, 189, 248), 80, 210)
    draw_glow_circle(grad, 1024, 1024, 480, (20, 184, 166), 50, 240)

    overlay = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    od = ImageDraw.Draw(overlay)
    cx, cy = 1024, 1024
    for rr, a in [(650, 20), (490, 26)]:
        od.ellipse((cx - rr, cy - rr, cx + rr, cy + rr), outline=(255, 255, 255, a), width=5)

    trunk_pts = [(420, 1024), (820, 1024)]
    top_pts = bezier_pts((820, 1024), (1090, 1024), (1120, 704), (1485, 704))
    bot_pts = bezier_pts((820, 1024), (1090, 1024), (1120, 1344), (1485, 1344))

    # Glow halo behind ribbons
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    draw_smooth_ribbon(gd, trunk_pts, 118, (220, 255, 242, 120))
    draw_smooth_ribbon(gd, top_pts, 136, (30, 238, 168, 195))
    draw_smooth_ribbon(gd, bot_pts, 104, (56, 189, 248, 135))
    glow = glow.filter(ImageFilter.GaussianBlur(48))
    overlay.alpha_composite(glow)

    od = ImageDraw.Draw(overlay)
    # Bottom branch (direct domestic lane)
    draw_smooth_ribbon(od, bot_pts, 74, (112, 208, 252, 235))
    draw_rounded_arrow(od, 1650, 1344, 1468, 104, (112, 208, 252, 240))

    # Top branch (ChatGPT / OpenAI express lane)
    draw_smooth_ribbon(od, top_pts, 86, (52, 245, 178, 255))
    draw_rounded_arrow(od, 1664, 704, 1460, 116, (52, 245, 178, 255))

    # Trunk (incoming traffic)
    draw_smooth_ribbon(od, trunk_pts, 82, (240, 253, 248, 250))
    od.ellipse((420 - 58, 1024 - 58, 420 + 58, 1024 + 58), fill=(240, 253, 248, 255))
    od.ellipse((420 - 26, 1024 - 26, 420 + 26, 1024 + 26), fill=(16, 185, 129, 255))

    # Central rounded hexagon prism
    hex_cx, hex_cy = 824, 1024
    h_glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    hd = ImageDraw.Draw(h_glow)
    draw_rounded_hex(hd, hex_cx, hex_cy, 232, 42, fill=(16, 217, 155, 165))
    h_glow = h_glow.filter(ImageFilter.GaussianBlur(44))
    overlay.alpha_composite(h_glow)

    od = ImageDraw.Draw(overlay)
    draw_rounded_hex(od, hex_cx, hex_cy, 214, 40, fill=(12, 25, 40, 255), outline=(104, 247, 198, 255), outline_w=24)

    # Inner AI 6-node geometric spark
    for i in range(6):
        ang = math.radians(-90 + i * 60)
        x2 = hex_cx + 96 * math.cos(ang)
        y2 = hex_cy + 96 * math.sin(ang)
        draw_smooth_ribbon(od, [(hex_cx, hex_cy), (x2, y2)], 26, (232, 253, 245, 255))
        od.ellipse((x2 - 22, y2 - 22, x2 + 22, y2 + 22), fill=(52, 245, 178, 255))
    od.ellipse((hex_cx - 42, hex_cy - 42, hex_cx + 42, hex_cy + 42), fill=(255, 255, 255, 255))

    grad.alpha_composite(overlay)

    # Apply rounded squircle mask + subtle glass rim highlight
    mask, pad = rounded_mask(S, radius=392)
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.paste(grad, (0, 0), mask)

    rim = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    rd = ImageDraw.Draw(rim)
    rd.rounded_rectangle((pad + 5, pad + 5, S - pad - 5, S - pad - 5), radius=386, outline=(255, 255, 255, 62), width=10)
    out.alpha_composite(rim)

    out_1024 = out.resize((FINAL, FINAL), Image.Resampling.LANCZOS)
    master_png = RES / "AppIcon_1024.png"
    out_1024.save(master_png)

    if ICONSET.exists():
        shutil.rmtree(ICONSET)
    ICONSET.mkdir(parents=True)

    specs = [
        (16, "icon_16x16.png"),
        (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"),
        (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"),
        (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"),
        (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"),
        (1024, "icon_512x512@2x.png"),
    ]
    for px_size, name in specs:
        out.resize((px_size, px_size), Image.Resampling.LANCZOS).save(ICONSET / name)

    icns_path = RES / "AppIcon.icns"
    subprocess.run(["iconutil", "-c", "icns", str(ICONSET), "-o", str(icns_path)], check=True)
    print(f"Generated {icns_path} ({icns_path.stat().st_size} bytes)")

if __name__ == "__main__":
    draw_icon()
