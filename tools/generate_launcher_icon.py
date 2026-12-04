from PIL import Image, ImageDraw, ImageFont
from pathlib import Path

# Pure black launcher artwork: white KM lettering only, with no blue details,
# matching the app's requested installation icon on phones and Android TV.
SIZE = 1024
OUT = Path("assets/km_app_icon.png")
OUT.parent.mkdir(parents=True, exist_ok=True)

image = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 255))
draw = ImageDraw.Draw(image)

font_path = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
font = ImageFont.truetype(font_path, 350)
label = "KM"
bbox = draw.textbbox((0, 0), label, font=font)
text_width = bbox[2] - bbox[0]
text_height = bbox[3] - bbox[1]
x = (SIZE - text_width) // 2 - bbox[0]
y = (SIZE - text_height) // 2 - bbox[1] - 8

draw.text((x, y), label, font=font, fill=(255, 255, 255, 255))
image.save(OUT, "PNG", optimize=True)
print(f"Generated {OUT}")
