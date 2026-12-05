#!/usr/bin/env python3
"""Draw iVM's app icon.

The artwork is the documentation favicon (docs/assets/favicon.svg) scaled 32x:
a dark plate, a translucent mint rounded square with a mint outline, and a
solid mint chip in the middle. Everything below is expressed in the favicon's
32-unit grid multiplied by 32, so the two stay in sync by construction.

Run from anywhere:

    python3 Tools/make_icon.py

Writes iVM/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png.
"""

from pathlib import Path

from PIL import Image, ImageDraw

# --- geometry, in points of the final 1024x1024 icon -------------------------

SIZE = 1024

# The favicon is a 32-unit grid; every value below is that grid times 32.
#   outer rect  x=7  y=7  w=18 h=18  rx=4   stroke 1.6
#   inner rect  x=12.5 y=12.5 w=7 h=7 rx=1.8
OUTER_BOX = (224, 224, 800, 800)      # 7 * 32, 25 * 32
OUTER_RADIUS = 128                    # 4 * 32
STROKE = 51                           # 1.6 * 32, centred on the path
INNER_BOX = (400, 400, 624, 624)      # 12.5 * 32, 19.5 * 32
INNER_RADIUS = 58                     # 1.8 * 32

# --- palette, straight from the stylesheet -----------------------------------

BACKGROUND = (0x0B, 0x0F, 0x11)       # graphite plate
MINT = (0x57, 0xF0, 0xB8)             # the one accent
PLATE_ALPHA = 41                      # fill-opacity .16 -> round(0.16 * 255)

SUPERSAMPLE = 4                       # draw big, downsample once with LANCZOS

OUT = (
    Path(__file__).resolve().parents[1]
    / "iVM"
    / "Resources"
    / "Assets.xcassets"
    / "AppIcon.appiconset"
    / "AppIcon-1024.png"
)


def _s(value: float) -> float:
    """Scale a point value into the supersampled canvas."""
    return value * SUPERSAMPLE


def _rounded(draw: ImageDraw.ImageDraw, box, radius, **kwargs) -> None:
    draw.rounded_rectangle(
        [_s(box[0]), _s(box[1]), _s(box[2]), _s(box[3])],
        radius=_s(radius),
        **kwargs,
    )


def _layer() -> Image.Image:
    return Image.new("RGBA", (_s(SIZE), _s(SIZE)), (0, 0, 0, 0))


def build() -> Image.Image:
    canvas = Image.new("RGB", (_s(SIZE), _s(SIZE)), BACKGROUND).convert("RGBA")

    # The translucent plate: mint at 16% over the graphite background.
    plate = _layer()
    _rounded(ImageDraw.Draw(plate), OUTER_BOX, OUTER_RADIUS, fill=MINT + (PLATE_ALPHA,))
    canvas = Image.alpha_composite(canvas, plate)

    # The outline. SVG strokes straddle the path, so the drawn rectangle is
    # expanded by half the stroke width and the radius grows with it.
    half = STROKE / 2
    ring = _layer()
    _rounded(
        ImageDraw.Draw(ring),
        (
            OUTER_BOX[0] - half,
            OUTER_BOX[1] - half,
            OUTER_BOX[2] + half,
            OUTER_BOX[3] + half,
        ),
        OUTER_RADIUS + half,
        outline=MINT + (255,),
        width=int(round(_s(STROKE))),
    )
    canvas = Image.alpha_composite(canvas, ring)

    # The solid chip.
    chip = _layer()
    _rounded(ImageDraw.Draw(chip), INNER_BOX, INNER_RADIUS, fill=MINT + (255,))
    canvas = Image.alpha_composite(canvas, chip)

    # One downsample, no rounding: iOS applies the mask itself.
    return canvas.convert("RGB").resize((SIZE, SIZE), Image.LANCZOS)


def main() -> None:
    icon = build()
    OUT.parent.mkdir(parents=True, exist_ok=True)
    icon.save(OUT, "PNG", optimize=True)
    print(f"wrote {OUT} ({OUT.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
