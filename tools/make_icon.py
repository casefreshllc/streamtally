"""Draws packaging/AppIcon.icns: a receipt on a dark tile.   pip install cairocffi pillow"""
import math
from pathlib import Path
import cairocffi as cairo
from PIL import Image, ImageFilter

S, ROOT = 1024, Path(__file__).resolve().parent.parent


def rgb(h, a=1.0):
    return tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)) + (a,)


def lin(y0, y1, *stops):
    g = cairo.LinearGradient(0, y0, 0, y1)
    for off, col in stops:
        g.add_color_stop_rgba(off, *col)
    return g


def squircle(c, x, y, w, n=5.0):
    r = w / 2
    for i in range(721):
        t = 2 * math.pi * i / 720
        px, py = math.cos(t), math.sin(t)
        c.line_to(x + r + r * math.copysign(abs(px) ** (2 / n), px), y + r + r * math.copysign(abs(py) ** (2 / n), py))
    c.close_path()


def rrect(c, x, y, w, h, r):
    c.new_sub_path()
    for cx, cy, a in ((x + w - r, y + r, -90), (x + w - r, y + h - r, 0), (x + r, y + h - r, 90), (x + r, y + r, 180)):
        c.arc(cx, cy, r, math.radians(a), math.radians(a + 90))
    c.close_path()


def receipt(c, x=312, y=232, w=400, h=560):
    r, teeth = 34, 8
    c.new_path()
    c.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    c.arc(x + w - r, y + r, r, 1.5 * math.pi, 2 * math.pi)
    c.line_to(x + w, y + h)
    step = w / teeth
    for i in range(teeth):
        c.line_to(x + w - step * (i + .5), y + h - 30)
        c.line_to(x + w - step * (i + 1), y + h)
    c.close_path()


def layer(draw):
    s = cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S)
    draw(cairo.Context(s))
    return Image.frombuffer("RGBA", (S, S), bytes(s.get_data()), "raw", "BGRa", s.get_stride(), 1).copy()


def tile(c):
    squircle(c, 100, 100, 824)
    c.set_source(lin(100, 924, (0, rgb("26262a")), (1, rgb("0f0f11"))))
    c.fill_preserve()
    c.clip_preserve()
    c.set_line_width(6)
    c.set_source(lin(100, 924, (0, (1, 1, 1, .18)), (.35, (1, 1, 1, .04)), (1, (1, 1, 1, .02))))
    c.stroke()


def fill(path, colour, *args):
    def draw(c):
        path(c, *args)
        c.set_source_rgba(*colour)
        c.fill()
    return draw


def paper(c):
    receipt(c)
    c.set_source(lin(232, 792, (0, rgb("ffffff")), (1, rgb("e6e7ee"))))
    c.fill()
    for i, w in enumerate((150, 190, 120)):
        y = 308 + i * 74
        rrect(c, 362, y, w, 30, 15)
        c.set_source_rgba(*rgb("a9acb8"))
        c.fill()
        rrect(c, 596, y, 66, 30, 15)
        c.set_source_rgba(*rgb("5b5e6b"))
        c.fill()
    rrect(c, 362, 560, 300, 124, 34)
    c.set_source(lin(560, 684, (0, rgb("4be08a")), (1, rgb("16a857"))))
    c.fill()
    c.select_font_face("DejaVu Sans", weight=cairo.FONT_WEIGHT_BOLD)
    c.set_font_size(104)
    xb, yb, w, h, *_ = c.text_extents("$")
    c.move_to(512 - w / 2 - xb, 622 - h / 2 - yb)
    c.set_source_rgba(1, 1, 1, 1)
    c.show_text("$")


out = Image.new("RGBA", (S, S))
out.alpha_composite(layer(fill(squircle, (0, 0, 0, .45), 100, 112, 824)).filter(ImageFilter.GaussianBlur(18)))
out.alpha_composite(layer(tile))
out.alpha_composite(layer(fill(receipt, rgb("2fd27a", .35))).filter(ImageFilter.GaussianBlur(46)))
out.alpha_composite(layer(paper))
out.save(ROOT / "packaging/AppIcon.icns",
         append_images=[out.resize((s, s), Image.LANCZOS) for s in (16, 32, 64, 128, 256, 512)])
out.resize((256, 256), Image.LANCZOS).save("/tmp/icon.png")
