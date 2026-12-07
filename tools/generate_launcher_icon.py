from PIL import Image, ImageDraw, ImageFont
from pathlib import Path

# Matches the existing in-app _logoBadge: near-black rounded square, KM-red
# outline and underline, and silver-white KM lettering.
SIZE = 1024
OUT = Path("assets/km_app_icon.png")
OUT.parent.mkdir(parents=True, exist_ok=True)

image = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 255))
draw = ImageDraw.Draw(image)
inset = 44
draw.rounded_rectangle(
    (inset, inset, SIZE - inset, SIZE - inset),
    radius=250,
    fill=(9, 9, 9, 255),
    outline=(229, 9, 53, 255),
    width=13,
)

font_path = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
font = ImageFont.truetype(font_path, 365)
label = "KM"
bbox = draw.textbbox((0, 0), label, font=font)
text_width = bbox[2] - bbox[0]
text_height = bbox[3] - bbox[1]
x = (SIZE - text_width) // 2 - bbox[0]
y = (SIZE - text_height) // 2 - bbox[1] - 25

mask = Image.new("L", (SIZE, SIZE), 0)
ImageDraw.Draw(mask).text((x, y), label, font=font, fill=255)
gradient = Image.new("RGBA", (SIZE, SIZE), (255, 255, 255, 0))
pixels = gradient.load()
for py in range(SIZE):
    shade = int(255 - 64 * py / max(1, SIZE - 1))
    for px in range(SIZE):
        pixels[px, py] = (shade, min(255, shade + 2), min(255, shade + 5), 255)
transparent = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
image.alpha_composite(Image.composite(gradient, transparent, mask))

# The red underline follows the same relative position as the in-app badge.
draw = ImageDraw.Draw(image)
draw.rounded_rectangle(
    (int(SIZE * 0.29), 838, int(SIZE * 0.71), 851),
    radius=7,
    fill=(229, 9, 53, 255),
)
image.save(OUT, "PNG", optimize=True)
print(f"Generated {OUT}")
