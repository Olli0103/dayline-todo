#!/usr/bin/env python3
"""Generates the OpenTodo app icon (WP-39, #69) from one set of numbers.

Writes:
  App/Shared/AppIcon.icon   Icon Composer file for iOS and macOS (1024 grid; default, dark,
                            and mono appearances, mono covering clear and tinted)
  Watch/AppIcon.icon        Icon Composer file for watchOS (1088 grid; no appearances)
  docs/images/app-icon/     PNG previews (needs Google Chrome and ImageMagick; skipped
                            with --no-previews)

The previews are approximations drawn in a browser. The real Liquid Glass rendering,
specular highlights and the system tint exist only in Icon Composer and on device.
After changing the icon in Icon Composer, keep this file in step or stop using it.

Usage (from the repo root): python3 docs/images/app-icon/generate.py [--no-previews]
"""

import json
import math
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
PREVIEWS = os.path.join(ROOT, "docs", "images", "app-icon")

# Colours (docs/ux-concept.md §4.3 and §4.7).
IRIS_LIGHT = "#4A4BD8"  # background, bottom
IRIS_GLOW = "#7A6BF0"  # background, top: a lighter violet
IRIS_DARK = "#7577FA"  # glyph in the dark appearance
NIGHT_TOP = "#2A2A33"  # dark background, top
NIGHT_BOTTOM = "#111116"  # dark background, bottom
WHITE = "#FFFFFF"
SUN_OPACITY = 0.5


def glyph(canvas, check_width, horizon_width, horizon_inset):
    """The glyph on a 1024 grid, centred on a canvas of the given size.

    A check whose vertex rests on the base line of a rising sun, above a horizon. Both
    arms run at 45 degrees; the long arm is 2.5 times the short one.
    """
    o = (canvas - 1024) / 2
    gap = 24  # clear space between the check and sun and the horizon
    vertex = (o + 456.0, o + 632.0)
    short_top = (vertex[0] - 132, vertex[1] - 132)
    long_top = (vertex[0] + 328, vertex[1] - 328)
    base = vertex[1] + check_width / 2  # the sun and the check's vertex stand on this line
    horizon_y = base + gap + horizon_width / 2
    return {
        "canvas": canvas,
        "check": [(short_top, vertex, check_width / 2), (vertex, long_top, check_width / 2)],
        "horizon": [((o + horizon_inset, horizon_y), (o + 1024 - horizon_inset, horizon_y), horizon_width / 2)],
        "sun": {"cx": o + 512.0, "base": base, "r": 240.0},
    }


SQUARE = glyph(1024, check_width=104, horizon_width=56, horizon_inset=192)
# watchOS: the same glyph, simplified for a small circle: heavier strokes, shorter horizon.
CIRCLE = glyph(1088, check_width=124, horizon_width=68, horizon_inset=236)

# Layer files, numbered back to front as Apple suggests.
SUN, HORIZON, CHECK = "1-sun", "2-horizon", "3-check"


def num(value):
    text = f"{value:.2f}".rstrip("0").rstrip(".")
    return "0" if text == "-0" else text


def capsule(p, q, r):
    """A filled stadium from p to q with radius r, as one closed subpath."""
    dx, dy = q[0] - p[0], q[1] - p[1]
    length = math.hypot(dx, dy)
    nx, ny = -dy / length * r, dx / length * r
    a = (p[0] + nx, p[1] + ny)
    b = (q[0] + nx, q[1] + ny)
    c = (q[0] - nx, q[1] - ny)
    d = (p[0] - nx, p[1] - ny)
    rr = num(r)
    return (
        f"M{num(a[0])},{num(a[1])} L{num(b[0])},{num(b[1])} "
        f"A{rr},{rr} 0 0 0 {num(c[0])},{num(c[1])} L{num(d[0])},{num(d[1])} "
        f"A{rr},{rr} 0 0 0 {num(a[0])},{num(a[1])} Z"
    )


def svg(canvas, title, path):
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{canvas}" height="{canvas}" '
        f'viewBox="0 0 {canvas} {canvas}">\n'
        f"  <title>{title}</title>\n"
        f'  <path fill="{WHITE}" d="{path}"/>\n'
        "</svg>\n"
    )


def layer_svgs(geometry):
    """Plain white shapes, no effects: colour, opacity and glass are set in icon.json."""
    canvas = geometry["canvas"]
    sun = geometry["sun"]
    left, right, r = sun["cx"] - sun["r"], sun["cx"] + sun["r"], num(sun["r"])
    return {
        SUN: svg(canvas, "Rising sun", f"M{num(left)},{num(sun['base'])} A{r},{r} 0 0 1 {num(right)},{num(sun['base'])} Z"),
        HORIZON: svg(canvas, "Horizon", " ".join(capsule(*s) for s in geometry["horizon"])),
        CHECK: svg(canvas, "Check", " ".join(capsule(*s) for s in geometry["check"])),
    }


def srgb(hex_colour, alpha=1.0):
    r, g, b = (int(hex_colour[i : i + 2], 16) / 255 for i in (1, 3, 5))
    return "srgb:" + ",".join(f"{c:.5f}" for c in (r, g, b, alpha))


def gradient(top, bottom):
    return {
        "linear-gradient": [srgb(top), srgb(bottom)],
        "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 0.7}},
    }


def layer(name, appearances, opacity=None):
    entry = {"glass": True, "image-name": f"{name}.svg", "name": name}
    if appearances:
        # Dark: Iris glyph. Mono (clear and tinted) keeps the white default, which the
        # system turns to glass or tints.
        entry["fill-specializations"] = [{"appearance": "dark", "value": {"solid": srgb(IRIS_DARK)}}]
    if opacity is not None:
        entry["opacity"] = opacity
    entry["position"] = {"scale": 1, "translation-in-points": [0, 0]}
    return entry


def icon_document(platforms, appearances):
    """Groups and layers are listed front to back, as in Icon Composer's sidebar."""
    document = {
        "groups": [
            {
                "layers": [layer(CHECK, appearances), layer(HORIZON, appearances)],
                "lighting": "combined",
                "name": "Glyph",
                "shadow": {"kind": "neutral", "opacity": 0.5},
                "specular": True,
                "translucency": {"enabled": True, "value": 0.2},
            },
            {
                "layers": [layer(SUN, appearances, opacity=SUN_OPACITY)],
                "name": "Sun",
                "shadow": {"kind": "none", "opacity": 0.5},
                "specular": True,
                "translucency": {"enabled": True, "value": 0.4},
            },
        ],
        "supported-platforms": platforms,
    }
    if appearances:
        document["fill-specializations"] = [
            {"value": gradient(IRIS_GLOW, IRIS_LIGHT)},
            {"appearance": "dark", "value": gradient(NIGHT_TOP, NIGHT_BOTTOM)},
        ]
    else:
        document["fill"] = gradient(IRIS_GLOW, IRIS_LIGHT)
    return document


def write_bundle(path, geometry, platforms, appearances):
    if os.path.isdir(path):
        shutil.rmtree(path)
    os.makedirs(os.path.join(path, "Assets"))
    for name, content in layer_svgs(geometry).items():
        with open(os.path.join(path, "Assets", f"{name}.svg"), "w", encoding="utf-8") as handle:
            handle.write(content)
    with open(os.path.join(path, "icon.json"), "w", encoding="utf-8") as handle:
        # Key order and " : " as Icon Composer writes them, so a re-save gives a small diff.
        json.dump(icon_document(platforms, appearances), handle, indent=2, sort_keys=True, separators=(",", " : "))
        handle.write("\n")


# Previews -------------------------------------------------------------------------------

# Background, glyph colour and the wallpaper behind the icon for each appearance.
APPEARANCES = {
    "default": {
        "bg": f"linear-gradient(180deg, {IRIS_GLOW} 0%, {IRIS_LIGHT} 70%)",
        "glyph": WHITE,
        "wallpaper": "linear-gradient(160deg, #F4E9DA, #CFD8F0)",
    },
    "dark": {
        "bg": f"linear-gradient(180deg, {NIGHT_TOP} 0%, {NIGHT_BOTTOM} 70%)",
        "glyph": IRIS_DARK,
        "wallpaper": "linear-gradient(160deg, #1B1D2B, #07080D)",
    },
    # Tinted dark with a sample tint (amber): the system tints the white glyph with the
    # user's colour on a dark background.
    "tinted": {
        "bg": "linear-gradient(180deg, #2B2620 0%, #14120F 70%)",
        "glyph": "#F2B45A",
        "wallpaper": "linear-gradient(160deg, #3A2E22, #0D0B09)",
    },
    # Clear light: frosted glass over the wallpaper, white glass glyph.
    "clear": {
        "bg": "rgba(255, 255, 255, 0.22)",
        "glyph": "rgba(255, 255, 255, 0.92)",
        "wallpaper": (
            "radial-gradient(circle at 20% 25%, #F58E6B 0 22%, transparent 45%), "
            "radial-gradient(circle at 80% 70%, #5B8DEF 0 25%, transparent 50%), "
            "linear-gradient(160deg, #F7C873, #7A5CC7)"
        ),
        "frosted": True,
    },
}


def preview_html(geometry, appearance, shape, wallpaper):
    a = APPEARANCES[appearance]
    size = geometry["canvas"]
    svgs = layer_svgs(geometry)

    def inline(name, opacity=1.0):
        body = svgs[name].split("\n", 1)[1].replace(f'fill="{WHITE}"', f'fill="{a["glyph"]}"')
        style = (
            f"position:absolute;inset:0;width:100%;height:100%;opacity:{opacity};"
            "filter:drop-shadow(0 10px 14px rgba(0,0,0,0.22));"
        )
        return body.replace("<svg ", f'<svg style="{style}" ', 1)

    radius = "50%" if shape == "circle" else "22.5%"
    frosted = "backdrop-filter:blur(36px) saturate(1.4);" if a.get("frosted") else ""
    rim = "box-shadow:inset 0 2px 3px rgba(255,255,255,0.45), inset 0 -2px 4px rgba(0,0,0,0.18);"
    sheen = (
        '<div style="position:absolute;inset:0;border-radius:inherit;'
        'background:linear-gradient(180deg, rgba(255,255,255,0.16), rgba(255,255,255,0) 45%);"></div>'
    )
    return f"""<!DOCTYPE html><html><head><meta charset="utf-8"><style>
html,body{{margin:0;width:{size}px;height:{size}px;overflow:hidden;background:{wallpaper or "transparent"};}}
#icon{{position:absolute;inset:0;border-radius:{radius};overflow:hidden;background:{a["bg"]};{frosted}{rim}}}
</style></head><body><div id="icon">{sheen}
{inline(SUN, SUN_OPACITY)}
{inline(HORIZON)}
{inline(CHECK)}
</div></body></html>"""


def strip_html(sizes, rows):
    """The icon at several pixel sizes side by side, one row per appearance."""
    lines = []
    for label, wallpaper, images in rows:
        # Dark text on the light wallpaper, white text on the others.
        ink = "color:#1D1D1F;text-shadow:none" if label == "Default" else ""
        cells = "".join(
            f'<div class="c" style="{ink}"><img src="file://{images[s]}" width="{s}" height="{s}">'
            f"<span>{s} px</span></div>"
            for s in sizes
        )
        lines.append(f'<div class="r" style="background:{wallpaper}"><b style="{ink}">{label}</b>{cells}</div>')
    return f"""<!DOCTYPE html><html><head><meta charset="utf-8"><style>
body{{margin:0;font:600 15px Helvetica,Arial,sans-serif;}}
.r{{display:flex;align-items:flex-end;gap:36px;padding:24px 32px;height:200px;}}
.r b{{width:90px;align-self:center;color:#fff;text-shadow:0 1px 2px rgba(0,0,0,.6);}}
.c{{display:flex;flex-direction:column;align-items:center;gap:8px;color:#fff;
text-shadow:0 1px 2px rgba(0,0,0,.6);font-weight:500;font-size:12px}}
</style></head><body>{"".join(lines)}</body></html>"""


def screenshot(html, out, width, height, workdir, transparent=False):
    page = os.path.join(workdir, "page.html")
    with open(page, "w", encoding="utf-8") as handle:
        handle.write(html)
    command = ["google-chrome", "--headless", "--no-sandbox", "--disable-gpu", "--hide-scrollbars"]
    if transparent:
        command.append("--default-background-color=00000000")
    command += [f"--window-size={width},{height}", f"--screenshot={out}", "file://" + page]
    subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # Drop timestamps and other metadata so an unchanged icon gives an identical file.
    subprocess.run(["convert", out, "-strip", out], check=True)


def render_previews():
    os.makedirs(PREVIEWS, exist_ok=True)
    work = tempfile.mkdtemp()
    sizes = (180, 60, 29)
    try:
        sets = (
            ("square", SQUARE, "icon", ("default", "dark", "tinted", "clear")),
            ("circle", CIRCLE, "watch", ("default",)),  # watchOS has no appearances
        )
        for shape, geometry, prefix, appearances in sets:
            canvas = geometry["canvas"]
            rows = []
            for appearance in appearances:
                a = APPEARANCES[appearance]
                # Full size: transparent around the icon, except clear, which needs a wallpaper.
                big = os.path.join(PREVIEWS, f"{prefix}-{appearance}-{canvas}.png")
                wallpaper = a["wallpaper"] if a.get("frosted") else None
                screenshot(preview_html(geometry, appearance, shape, wallpaper), big, canvas, canvas, work, True)
                source = big
                if wallpaper:
                    # Cut the wallpaper away again; the strip puts its own behind the icon.
                    source = os.path.join(work, "masked.png")
                    r = canvas * 0.225
                    shape_mask = f"roundrectangle 0,0,{canvas - 1},{canvas - 1},{r},{r}"
                    subprocess.run(
                        ["convert", big, "-alpha", "set", "(", "-size", f"{canvas}x{canvas}", "xc:none", "-fill", "white",
                         "-draw", shape_mask, ")", "-compose", "DstIn", "-composite", source],
                        check=True,
                    )
                images = {}
                for s in sizes:
                    small = os.path.join(work, f"{prefix}-{appearance}-{s}.png")
                    subprocess.run(["convert", source, "-filter", "Lanczos", "-resize", f"{s}x{s}", small], check=True)
                    images[s] = small
                rows.append((appearance.capitalize(), a["wallpaper"], images))
            out = os.path.join(PREVIEWS, f"{prefix}-sizes.png")
            screenshot(strip_html(sizes, rows), out, 600, 248 * len(rows), work)
    finally:
        shutil.rmtree(work)


def main():
    write_bundle(os.path.join(ROOT, "App", "Shared", "AppIcon.icon"), SQUARE, {"squares": "shared"}, True)
    write_bundle(os.path.join(ROOT, "Watch", "AppIcon.icon"), CIRCLE, {"circles": ["watchOS"]}, False)
    if "--no-previews" not in sys.argv:
        render_previews()


if __name__ == "__main__":
    main()
