#!/usr/bin/env python3
"""Compares the pictures of two directories: compare.py <dos> <love11> <out> <limit>
Fails if more than `limit` percent of the pixels differ"""
import sys, os
from PIL import Image, ImageChops


def load(path):
    # Transparent pixels, which are black on the screen, can have any color
    image = Image.open(path).convert("RGBA")
    black = Image.new("RGB", image.size)
    black.paste(image, mask=image.getchannel("A"))
    return black


dos, love, out = sys.argv[1:4]
limit = float(sys.argv[4])
names = sorted(n for n in os.listdir(love) if n.lower().endswith(".png"))
found = {n.lower(): n for n in os.listdir(dos)}
missing = [n for n in found if n.endswith(".png") and n not in [m.lower() for m in names]]
same = total = differing = 0
worst = []
for name in names:
    if name.lower() not in found:
        missing.append(name)
        continue
    a = load(os.path.join(dos, found[name.lower()]))
    b = load(os.path.join(love, name))
    if a.size != b.size:
        sys.exit("%s: sizes differ: %s, %s" % (name, a.size, b.size))
    count = sum(1 for p, q in zip(a.getdata(), b.getdata()) if p != q)
    total += a.size[0] * a.size[1]
    differing += count
    if count == 0:
        same += 1
        continue
    worst.append((count, name))
    # DOS, love11 and where they differ
    mask = ImageChops.difference(a, b).convert("L").point(lambda v: 255 if v else 0)
    sheet = Image.new("RGB", (a.size[0] * 3, a.size[1]))
    for i, im in enumerate((a, b, mask.convert("RGB"))):
        sheet.paste(im, (i * a.size[0], 0))
    os.makedirs(out, exist_ok=True)
    sheet.save(os.path.join(out, name))
print("%d of %d pictures are the same, %d of %d pixels differ (%.4f%%)" % (
    same, len(names), differing, total, 100.0 * differing / max(total, 1)))
for count, name in sorted(worst, reverse=True)[:10]:
    print("  %s: %d pixels" % (name, count))
if missing:
    print("  missing: " + " ".join(missing))
failed = 100.0 * differing > limit * total or missing or not names
print("  FAIL" if failed else "  ok")
sys.exit(1 if failed else 0)
