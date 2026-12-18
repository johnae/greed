# recolour.py SRC OUT DARK_HEX LIGHT_HEX
import sys
import numpy as np
from PIL import Image

src, out, dark, light = sys.argv[1:5]
a = np.asarray(Image.open(src).convert("RGBA")).astype(float)
lum = (0.2126 * a[..., 0] + 0.7152 * a[..., 1] + 0.0722 * a[..., 2]) / 255
visible = a[..., 3] > 0
lo, hi = np.percentile(lum[visible], 2), np.percentile(lum[visible], 98)
t = np.clip((lum - lo) / (hi - lo), 0, 1)[..., None]
hexrgb = lambda h: np.array([int(h[i:i + 2], 16) for i in (1, 3, 5)], float)
d, l = hexrgb(dark), hexrgb(light)
rgba = np.empty_like(a)
rgba[..., :3] = d + (l - d) * t
rgba[..., 3] = a[..., 3]
Image.fromarray(rgba.astype(np.uint8)).save(out)
