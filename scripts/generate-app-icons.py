#!/usr/bin/env python3
"""Regenerate launcher resources from the approved artwork (Pillow 11.3.0)."""

import json
from pathlib import Path

from PIL import Image


ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "mobile/android/app/src/main/res"
IOS = ROOT / "mobile/ios/Runner/Assets.xcassets/AppIcon.appiconset"
SOURCE = ROOT / "mobile/assets/branding/xon-icon-ink-v2.png"
DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}


def save(image, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, optimize=True)


def main():
    with Image.open(SOURCE) as source:
        if source.width != source.height:
            raise ValueError("The approved icon artwork must be square")
        artwork = source.convert("RGB")

    # Android 24–25 use density-specific legacy launcher resources.
    for density, scale in DENSITIES.items():
        edge = round(48 * scale)
        save(
            artwork.resize((edge, edge), Image.Resampling.LANCZOS),
            RES / f"mipmap-{density}/ic_launcher.png",
        )

    # Android 26+: 108 dp layers at xxxhdpi. The 84 dp artwork keeps the
    # selected wide monogram inside the central 66 dp safe zone. Transparent
    # outer padding lets the white background extend under launcher masks.
    foreground = Image.new("RGBA", (432, 432), (0, 0, 0, 0))
    foreground.paste(artwork.resize((336, 336), Image.Resampling.LANCZOS), (48, 48))
    save(foreground, RES / "drawable-nodpi/ic_launcher_foreground.png")

    # Use the existing asset catalog as the source of iPhone/iPad size slots.
    catalog = json.loads((IOS / "Contents.json").read_text())
    generated = set()
    for slot in catalog["images"]:
        filename = slot.get("filename")
        if filename is None or filename in generated:
            continue
        width, height = map(float, slot["size"].split("x"))
        scale = float(slot["scale"].removesuffix("x"))
        size = (round(width * scale), round(height * scale))
        save(artwork.resize(size, Image.Resampling.LANCZOS), IOS / filename)
        generated.add(filename)

    print(f"Generated 5 legacy Android, 1 adaptive foreground, {len(generated)} iOS icons")


if __name__ == "__main__":
    main()
