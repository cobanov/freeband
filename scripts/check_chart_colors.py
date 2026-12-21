"""Guard the solid foreground colours used on the dashboard and chart cards."""
import json
from pathlib import Path

colors = json.loads((Path(__file__).resolve().parents[1] / "design/tokens.json").read_text())["color"]


def luminance(name, theme):
    entry = colors[name]
    if "ref" in entry:
        return luminance(entry["ref"], theme)
    rgb = entry.get(theme, entry[theme.removesuffix("Contrast")])
    channels = (int(rgb[i:i+2], 16) / 255 for i in (1, 3, 5))
    linear = (x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in channels)
    return sum(a * b for a, b in zip(linear, (0.2126, 0.7152, 0.0722)))


pairs = [("onAction", "action", 4.5)]
for bg in ("surface", "canvas"):
    pairs.extend((fg, bg, 4.5) for fg in ("textPrimary", "textSecondary", "good", "fair", "low"))
    pairs.extend((fg, bg, 3) for fg in ("stageDeep", "stageLight", "stageRem", "stageAwake", "heart", "activity"))
errors = []
for theme in ("light", "dark", "lightContrast", "darkContrast"):
    for fg, bg, threshold in pairs:
        lo, hi = sorted(luminance(c, theme) for c in (fg, bg))
        ratio = (hi + 0.05) / (lo + 0.05)
        if ratio < threshold:
            errors.append(f"{theme} {fg} on {bg} at {ratio:.2f} falls below {threshold}")
if errors:
    raise SystemExit("\n".join(errors))
print(f"{4 * len(pairs)} solid colour combinations passed")
