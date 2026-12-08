from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ICON_OUT = Path("assets/km_app_icon.png")
BANNER_OUT = Path("android/app/src/main/res/drawable-nodpi/km_banner_art.png")
FONT_PATH = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"


def centered_km(width: int, height: int, font_size: int) -> Image.Image:
    image = Image.new("RGBA", (width, height), (0, 0, 0, 255))
    draw = ImageDraw.Draw(image)
    font = ImageFont.truetype(FONT_PATH, font_size)
    bounds = draw.textbbox((0, 0), "KM", font=font)
    text_width, text_height = bounds[2] - bounds[0], bounds[3] - bounds[1]
    x = (width - text_width) // 2 - bounds[0]
    y = (height - text_height) // 2 - bounds[1]
    draw.text((x, y), "KM", font=font, fill=(255, 255, 255, 255))
    return image


ICON_OUT.parent.mkdir(parents=True, exist_ok=True)
BANNER_OUT.parent.mkdir(parents=True, exist_ok=True)
# Installation artwork only. The in-app top-left KM badge is separate Flutter UI.
centered_km(1024, 1024, 430).save(ICON_OUT, "PNG", optimize=True)
# True 16:9 Android TV banner; never stretch a square launcher icon.
centered_km(1280, 720, 470).save(BANNER_OUT, "PNG", optimize=True)
print(f"Generated launcher icon: {ICON_OUT}")
print(f"Generated Android TV banner: {BANNER_OUT}")
