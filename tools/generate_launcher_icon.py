from PIL import Image, ImageDraw, ImageFont, ImageFilter
from pathlib import Path

SIZE = 1024
OUT = Path("assets/km_app_icon.png")
OUT.parent.mkdir(parents=True, exist_ok=True)

# Pillow is installed by the build workflow before this script runs.
# Match the in-app _logoBadge: pure black circular badge, white KM lettering,
# and a restrained cool-blue rim/glow. Keep the circle comfortably inside
# the square so Android's circular and squircle masks never crop the mark.
im = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 255))
cx = cy = SIZE // 2
radius = 465

glow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
gd = ImageDraw.Draw(glow)
gd.ellipse((cx-radius-5, cy-radius-5, cx+radius+5, cy+radius+5),
           outline=(40, 145, 255, 115), width=15)
glow = glow.filter(ImageFilter.GaussianBlur(25))
im = Image.alpha_composite(im, glow)

draw = ImageDraw.Draw(im)
draw.ellipse((cx-radius, cy-radius, cx+radius, cy+radius),
             fill=(0, 0, 0, 255), outline=(115, 195, 255, 190), width=9)

font_path = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
font = ImageFont.truetype(font_path, 350)
label = "KM"
bbox = draw.textbbox((0, 0), label, font=font)
x = (SIZE - (bbox[2]-bbox[0])) // 2 - bbox[0]
y = (SIZE - (bbox[3]-bbox[1])) // 2 - bbox[1] - 8
draw.text((x, y), label, font=font, fill=(255, 255, 255, 255))

im.save(OUT, "PNG", optimize=True)
print(f"Generated {OUT}")
