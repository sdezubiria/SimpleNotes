# Turns the hand-drawn sketch into a 1024px macOS icon (icon.png):
# only the inner post-it note, black lines on white, transparent around it.
import sys
import numpy as np
from PIL import Image, ImageFilter, ImageDraw

here = sys.argv[1] if len(sys.argv) > 1 else "."
src = Image.open(f"{here}/sketch.png").convert("L")
crop = src.crop((320, 730, 565, 975))           # the whole drawing
g = np.asarray(crop, dtype=np.float32)
# paper has a shadow gradient -> normalise against the local background
bg = np.asarray(crop.filter(ImageFilter.MaxFilter(15)).filter(ImageFilter.GaussianBlur(12)), dtype=np.float32)
ink = np.clip((bg - g) / 70.0, 0, 1)
ink[ink < 0.25] = 0

S = 1024
big = Image.fromarray((ink * 255).astype(np.uint8)).resize((S, S), Image.LANCZOS)
big = big.filter(ImageFilter.GaussianBlur(1.2))
a = np.asarray(big, dtype=np.float32) / 255
a = np.clip((a - 0.45) / 0.25, 0, 1)            # crisp, antialiased strokes

# drop the outer rounded-square stroke: flood-fill it away from its leftmost point
binary = Image.fromarray(((a > 0.2) * 255).astype(np.uint8)).copy()
row = np.asarray(binary)[S // 2]
seed_x = int(np.argmax(row > 0))
ImageDraw.floodfill(binary, (seed_x, S // 2), 0)
keep = np.asarray(binary.filter(ImageFilter.MaxFilter(5)), dtype=np.float32) / 255
a = a * keep
ink_img = Image.fromarray((a * 255).astype(np.uint8))

# white fill inside the note: close small gaps, flood-fill the outside
closed = ink_img.point(lambda v: 255 if v > 60 else 0).filter(ImageFilter.MaxFilter(21))
ImageDraw.floodfill(closed, (0, 0), 128)
inside = closed.point(lambda v: 0 if v == 128 else 255).filter(ImageFilter.MinFilter(35))
ink_img = ink_img.filter(ImageFilter.MinFilter(9))       # thinner pen line

out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
out.paste(Image.new("RGBA", (S, S), (255, 255, 255, 255)), (0, 0), inside)
out.paste(Image.new("RGBA", (S, S), (0, 0, 0, 255)), (0, 0), ink_img)

out = out.crop(out.getbbox())

# little smiley face, drawn with a slightly wobbly pen so it matches the sketch
import math, random
random.seed(7)
W, H = out.size
face = Image.new("L", (W * 4, H * 4), 0)
d = ImageDraw.Draw(face)
pen = W * 0.026 * 4
def dot(cx, cy, r):
    d.ellipse(((cx - r) * W * 4, (cy - r * W / H) * H * 4, (cx + r) * W * 4, (cy + r * W / H) * H * 4), fill=255)
dot(0.385, 0.425, 0.024)                       # left eye
dot(0.775, 0.405, 0.024)                       # right eye
pts = []
for i in range(25):                            # smile: shallow arc with a hand-drawn wobble
    t = i / 24
    x = 0.485 + 0.20 * t
    y = 0.425 + 0.075 * math.sin(math.pi * t) + random.uniform(-0.003, 0.003)
    pts.append((x * W * 4, y * H * 4))
d.line(pts, fill=255, width=round(pen), joint="curve")
for x, y in (pts[0], pts[-1]):                 # round pen ends
    d.ellipse((x - pen / 2, y - pen / 2, x + pen / 2, y + pen / 2), fill=255)
face = face.resize((W, H), Image.LANCZOS)
out.paste(Image.new("RGBA", (W, H), (0, 0, 0, 255)), (0, 0), face)

# note-only layer for the new-style icon (Assets/AppIcon.icon)
k2 = 600 / max(out.size)
layer = out.resize((round(out.width * k2), round(out.height * k2)), Image.LANCZOS)
lc = Image.new("RGBA", (S, S), (0, 0, 0, 0))
lc.paste(layer, ((S - layer.width) // 2, (S - layer.height) // 2), layer)
lc.save(f"{here}/AppIcon.icon/Assets/note.png")

# white rounded tile on the macOS icon grid (824px, ~185px corners), note centred on it
k = 560 / max(out.size)
out = out.resize((round(out.width * k), round(out.height * k)), Image.LANCZOS)
canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
tile = Image.new("L", (S * 4, S * 4), 0)
ImageDraw.Draw(tile).rounded_rectangle((100 * 4, 100 * 4, 924 * 4, 924 * 4), radius=185 * 4, fill=255)
canvas.paste(Image.new("RGBA", (S, S), (255, 255, 255, 255)), (0, 0), tile.resize((S, S), Image.LANCZOS))
canvas.paste(out, ((S - out.width) // 2, (S - out.height) // 2), out)
canvas.save(f"{here}/icon.png")
