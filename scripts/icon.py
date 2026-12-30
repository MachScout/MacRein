#!/usr/bin/env python3
"""Draws the icon of MacRein.app: a screen, and a pointer on a rein. Usage: icon.py <folder>/MacRein.icon

The result is a document of Icon Composer, from which actool makes the icon, also tinted and for macOS 15."""
import json, pathlib, sys

out = pathlib.Path(sys.argv[1])
(out / "Assets").mkdir(parents=True, exist_ok=True)


def layer(name, shape, color):
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{shape}</svg>\n'
    (out / "Assets" / f"{name}.svg").write_text(svg)
    return {"image-name": f"{name}.svg", "name": name, "fill": {"solid": color}}


def group(*layers, translucent=False):
    return {"layers": list(layers), "shadow": {"kind": "neutral", "opacity": 0.4}, "translucency": {"enabled": translucent, "value": 0.4}}


def strap(path, width): return f'<path d="{path}" fill="none" stroke="#fff" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round"/>'


white, gold = "srgb:1,1,1,1", "srgb:1,0.76,0.32,1"
# From the tail of the pointer over the edge of the screen to a loop for the hand.
rein = "M500 512 C560 640 700 560 706 690 C712 830 560 900 440 850 C330 804 352 690 460 700 C560 709 640 790 760 830"
pointer = '<path d="M352 268 L352 566 L424 502 L476 616 L540 588 L488 476 L584 470 Z" fill="#fff" stroke="#fff" stroke-width="26" stroke-linejoin="round"/>'
screen = '<path fill-rule="evenodd" d="M246 176 H778 A86 86 0 0 1 864 262 V594 A86 86 0 0 1 778 680 H246 A86 86 0 0 1 160 594 V262 A86 86 0 0 1 246 176 Z M250 224 A42 42 0 0 0 208 266 V590 A42 42 0 0 0 250 632 H774 A42 42 0 0 0 816 590 V266 A42 42 0 0 0 774 224 Z" fill="#fff"/>'
background = {"linear-gradient": ["srgb:0.56,0.36,0.90,1", "srgb:0.29,0.13,0.60,1"]}
icon = {
    # The same in light and dark appearance.
    "fill-specializations": [
        {"value": background}, {"appearance": "dark", "value": background},
    ],
    # The first group is in front.
    "groups": [
        group(layer("pointer", pointer, white)),
        group(layer("rein", strap(rein, 46), gold)),
        group(layer("screen", screen, "srgb:1,1,1,0.9"), translucent=True),
    ],
    "supported-platforms": {"squares": ["macOS"]},
}
(out / "icon.json").write_text(json.dumps(icon, indent=2) + "\n")
