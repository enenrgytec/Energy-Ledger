#!/usr/bin/env python3
"""生成 2.7 极简液态玻璃 ¥ App 图标（1024x1024 RGB 不透明 PNG，全幅方形，无预加圆角）。

纯几何绘制（不依赖字体文件）：深蓝→天青渐变底 + 柔光高光 + 半透明玻璃质感 ¥ 符号。
可重复运行：python Tools/make_app_icon.py
"""
import math
import os

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "EnergyLedger", "Resources", "Assets.xcassets", "AppIcon.appiconset",
                   "EnergyLedger_AppIcon_1024.png")
SIZE = 1024
SS = 4  # supersampling
S = SIZE * SS


def lerp(a, b, t):
    return a + (b - a) * t


def clamp(x, lo=0.0, hi=1.0):
    return max(lo, min(hi, x))


def background():
    """深蓝 → 亮天青的对角渐变 + 左上柔光 + 右下冷光晕。"""
    small = 256
    img = Image.new("RGB", (small, small))
    px = img.load()
    for y in range(small):
        for x in range(small):
            u, v = x / (small - 1), y / (small - 1)
            t = clamp((u * 0.45 + v * 0.55) * 1.05)
            # 三段色：深海蓝 → 宝石蓝 → 晴空青
            if t < 0.55:
                k = t / 0.55
                r = lerp(8, 26, k)
                g = lerp(58, 122, k)
                b = lerp(176, 250, k)
            else:
                k = (t - 0.55) / 0.45
                r = lerp(26, 88, k)
                g = lerp(122, 205, k)
                b = lerp(250, 255, k)
            # 左上柔光
            glow = math.exp(-((u - 0.24) ** 2 + (v - 0.18) ** 2) / 0.10)
            r = lerp(r, 150, 0.35 * glow)
            g = lerp(g, 224, 0.35 * glow)
            b = lerp(b, 255, 0.35 * glow)
            # 右下冷色反射
            rim = math.exp(-((u - 0.88) ** 2 + (v - 0.92) ** 2) / 0.09)
            r = lerp(r, 120, 0.22 * rim)
            g = lerp(g, 232, 0.22 * rim)
            b = lerp(b, 255, 0.22 * rim)
            px[x, y] = (int(round(r)), int(round(g)), int(round(b)))
    return img.resize((S, S), Image.Resampling.BICUBIC)


def draw_yen(layer_size):
    """在透明图层上绘制 ¥ 符号的多层（阴影 / 玻璃体 / 高光）。返回 (shadow, body, highlight)。"""
    w = layer_size
    cx = w * 0.5
    # 几何比例（相对画布）
    top_y = w * 0.215
    fork_y = w * 0.505
    stem_bottom = w * 0.815
    arm_half = w * 0.185
    bar_half = w * 0.170
    stroke = w * 0.092
    bar_y1 = w * 0.565
    bar_y2 = w * 0.675

    def pts():
        return {
            "arm_l": [(cx - arm_half, top_y), (cx, fork_y)],
            "arm_r": [(cx + arm_half, top_y), (cx, fork_y)],
            "stem": [(cx, fork_y - stroke * 0.2), (cx, stem_bottom)],
            "bar1": [(cx - bar_half, bar_y1), (cx + bar_half, bar_y1)],
            "bar2": [(cx - bar_half, bar_y2), (cx + bar_half, bar_y2)],
        }

    def stroke_all(draw, fill, width):
        r = width / 2
        for seg in pts().values():
            (x1, y1), (x2, y2) = seg
            draw.line([(x1, y1), (x2, y2)], fill=fill, width=int(width))
            for (x, y) in ((x1, y1), (x2, y2)):
                draw.ellipse([x - r, y - r, x + r, y + r], fill=fill)

    shadow = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    offset = w * 0.020
    for seg in pts().values():
        (x1, y1), (x2, y2) = seg
        r = stroke / 2
        sd.line([(x1 + offset * 0.4, y1 + offset), (x2 + offset * 0.4, y2 + offset)],
                fill=(4, 28, 96, 150), width=int(stroke))
        for (x, y) in ((x1, y1), (x2, y2)):
            sd.ellipse([x + offset * 0.4 - r, y + offset - r, x + offset * 0.4 + r, y + offset + r],
                       fill=(4, 28, 96, 150))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=w * 0.022))

    # 玻璃体：垂直渐变（上白下淡蓝）+ 半透明
    mask = Image.new("L", (w, w), 0)
    md = ImageDraw.Draw(mask)
    stroke_all(md, 255, stroke)
    body_grad = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    gp = body_grad.load()
    for y in range(w):
        t = clamp((y - top_y) / (stem_bottom - top_y))
        r = int(lerp(255, 224, t))
        g = int(lerp(255, 246, t))
        b = int(lerp(255, 255, t))
        a = int(lerp(236, 190, t))
        for x in range(w):
            gp[x, y] = (r, g, b, a)
    body = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    body.paste(body_grad, (0, 0), mask)

    # 顶部高光：沿 stroke 左上内缘的细亮线
    highlight = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    hd = ImageDraw.Draw(highlight)
    inner = stroke * 0.30
    for seg in pts().values():
        (x1, y1), (x2, y2) = seg
        off = -stroke * 0.26
        hd.line([(x1 + off, y1 + off), (x2 + off, y2 + off)],
                fill=(255, 255, 255, 235), width=int(inner))
    # 限制高光只出现在符号内
    hl_mask = Image.new("L", (w, w), 0)
    ImageDraw.Draw(hl_mask).bitmap((0, 0), mask, 255)
    highlight.putalpha(Image.composite(highlight.getchannel("A"), Image.new("L", (w, w), 0), mask))
    highlight = highlight.filter(ImageFilter.GaussianBlur(radius=w * 0.0035))
    return shadow, body, highlight


def main():
    base = background().convert("RGBA")
    # 柔和玻璃光斑（极简，只保留一层很淡的圆形折射）
    bubble = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    bd = ImageDraw.Draw(bubble)
    pad = int(S * 0.06)
    bd.ellipse([pad, pad, S - pad, S - pad], fill=(255, 255, 255, 16), outline=(255, 255, 255, 46), width=int(S * 0.006))
    bubble = bubble.filter(ImageFilter.GaussianBlur(radius=S * 0.010))
    base = Image.alpha_composite(base, bubble)

    shadow, body, highlight = draw_yen(S)
    base = Image.alpha_composite(base, shadow)
    base = Image.alpha_composite(base, body)
    base = Image.alpha_composite(base, highlight)

    out = base.convert("RGB").resize((SIZE, SIZE), Image.Resampling.LANCZOS)
    out.save(OUT, "PNG", optimize=True)
    # 自检：纯 RGB、1024
    chk = Image.open(OUT)
    assert chk.size == (SIZE, SIZE) and chk.mode == "RGB", (chk.size, chk.mode)
    print("wrote", OUT, os.path.getsize(OUT), "bytes", chk.size, chk.mode)


if __name__ == "__main__":
    main()
