#!/usr/bin/env python3
"""Energy Ledger App 图标生成器 —— 极简 Liquid Glass ¥ 风格（1024×1024，不透明 RGB PNG）。

2.4 设计要求：
- 背景：柔和的浅蓝到科技蓝渐变，干净、纯粹，无复杂纹理与多余装饰；
- 中央主体：只保留一个玻璃质感 ¥ 符号，居中、圆润立体边缘、柔和折射、细腻高光与冰蓝/白色反光；
- 禁止：E 字母、钱包、银行卡、金币、钞票、圆环/光带、多个货币符号、任何中英文文字、星芒装饰；
- 不预加圆角遮罩、不加白色外边框、无透明通道：完整正方形铺满，由 iOS 系统应用圆角遮罩。

依赖 numpy + Pillow（仅用于生成阶段，运行时工程不含任何依赖）：
    python Tools/make_app_icon.py            # 生成 AppIcon.png
    python Tools/make_app_icon.py --preview  # 额外输出 build/appicon_preview.png 供人工核对
"""
import math
import os
import sys

import numpy as np
from PIL import Image, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICON_PATH = os.path.join(
    ROOT, "EnergyLedger", "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png"
)
PREVIEW_PATH = os.path.join(ROOT, "build", "appicon_preview.png")

SIZE = 1024
SS = 2  # 2x 超采样后再箱式缩减，得到干净的抗锯齿边缘
W = SIZE * SS
AA = 0.9 / SS


# ----------------------------------------------------------------------------
# 基础工具
# ----------------------------------------------------------------------------

def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def cover(sdf, aa=AA):
    """有符号距离（内部为负）→ 抗锯齿覆盖率 0..1。"""
    return np.clip(0.5 - sdf / aa, 0.0, 1.0).astype(np.float32)


def sd_circle(x, y, cx, cy, r):
    return (np.hypot(x - cx, y - cy) - r).astype(np.float32)


def sd_segment(x, y, ax, ay, bx, by):
    pax, pay = x - ax, y - ay
    bax, bay = bx - ax, by - ay
    h = np.clip((pax * bax + pay * bay) / (bax * bax + bay * bay), 0.0, 1.0)
    return np.hypot(pax - bax * h, pay - bay * h).astype(np.float32)


def sd_round_rect(x, y, hw, hh, r):
    qx = np.abs(x) - (hw - r)
    qy = np.abs(y) - (hh - r)
    outside = np.hypot(np.maximum(qx, 0.0), np.maximum(qy, 0.0))
    inside = np.minimum(np.maximum(qx, qy), 0.0)
    return (outside + inside - r).astype(np.float32)


def _to_l(mask):
    return Image.fromarray(np.clip(mask * 255.0, 0.0, 255.0).astype(np.uint8), mode="L")


def blur_mask(mask, radius):
    """radius 以 1024 设计像素为单位（内部按超采样倍率换算）。"""
    if radius <= 0:
        return mask
    img = _to_l(mask).filter(ImageFilter.GaussianBlur(radius * SS))
    return np.asarray(img, dtype=np.float32) / 255.0


def shift_mask(mask, dx, dy):
    """在画布上平移遮罩（dx 向右、dy 向下，单位：设计像素）。"""
    sx, sy = int(round(dx * SS)), int(round(dy * SS))
    out = np.zeros_like(mask)
    if abs(sx) >= W or abs(sy) >= W:
        return out
    h, w = mask.shape
    ys0, ys1 = max(0, sy), min(h, h + sy)
    xs0, xs1 = max(0, sx), min(w, w + sx)
    out[ys0:ys1, xs0:xs1] = mask[ys0 - sy:ys1 - sy, xs0 - sx:xs1 - sx]
    return out


def over(canvas, color, alpha):
    """标准 source-over 合成；color 可以是 (r,g,b) 或 HxWx3 数组。"""
    a = np.clip(alpha, 0.0, 1.0).astype(np.float32)[..., None]
    if isinstance(color, np.ndarray) and color.ndim == 3:
        rgb = color
    else:
        rgb = np.array(color, dtype=np.float32)[None, None, :]
    canvas[:] = canvas * (1.0 - a) + rgb * a


# ----------------------------------------------------------------------------
# 主体绘制：蓝色液态玻璃背景 + 唯一玻璃 ¥
# ----------------------------------------------------------------------------

def render_icon():
    xs = (np.arange(W, dtype=np.float32) + 0.5) / SS
    ys = (np.arange(W, dtype=np.float32) + 0.5) / SS
    X, Y = np.meshgrid(xs, ys)
    cx = cy = 512.0

    # ---------- A. 背景：浅冰蓝 → 天蓝 → 科技蓝的柔和斜向渐变 ----------
    t = np.clip((X * 0.40 + Y * 0.60) / 1024.0, 0.0, 1.0)
    c_top = np.array([0.66, 0.89, 1.00], dtype=np.float32)   # 左上浅冰蓝
    c_mid = np.array([0.23, 0.60, 1.00], dtype=np.float32)   # 中段天蓝
    c_bot = np.array([0.07, 0.38, 0.93], dtype=np.float32)   # 右下科技蓝
    k1 = smoothstep(0.0, 0.55, t)[..., None]
    k2 = smoothstep(0.48, 1.0, t)[..., None]
    canvas = ((c_top * (1.0 - k1) + c_mid * k1) * (1.0 - k2) + c_bot * k2).astype(np.float32)

    # 左上柔和天光（大面积、低对比，避免"纹理感"）
    glow_tl = np.exp(-(np.hypot((X - 190.0) / 1024.0, (Y - 130.0) / 1024.0) / 0.46) ** 2)
    canvas += glow_tl[..., None] * np.array([0.13, 0.10, 0.05], dtype=np.float32) * 0.55
    # 右下冰蓝反光
    glow_br = np.exp(-(np.hypot((X - 880.0) / 1024.0, (Y - 900.0) / 1024.0) / 0.40) ** 2)
    canvas += glow_br[..., None] * np.array([0.02, 0.16, 0.12], dtype=np.float32) * 0.55
    # 一道很宽很软的斜向玻璃光泽（只是明暗过渡，不是装饰光带）
    sheen = np.exp(-(((X * 0.64 + Y * 0.36) - 430.0) / 195.0) ** 2) * 0.045
    canvas += sheen[..., None] * np.array([0.85, 0.96, 1.0], dtype=np.float32)
    # 极轻暗角，让中央主体更聚焦
    rv = np.hypot((X - cx) / 780.0, (Y - cy) / 780.0)
    canvas *= (1.0 - 0.12 * smoothstep(0.66, 1.10, rv))[..., None]
    # 细颗粒防渐变色带（幅度极小，肉眼不可见纹理）
    rng = np.random.default_rng(20261224)
    grain = rng.normal(0.0, 1.0, (SIZE, SIZE)).astype(np.float32)
    grain = np.repeat(np.repeat(grain, SS, axis=0), SS, axis=1)
    canvas += grain[..., None] * 0.004

    # ---------- B. 唯一主体：玻璃质感 ¥ ----------
    gx, gy = X - cx, Y - (cy + 2.0)
    sw = 47.0
    # 两撇 + 竖干 + 两道横杠（圆头胶囊 SDF 并集，连接处自然圆润）
    arm_l = sd_segment(gx, gy, -170.0, -226.0, -6.0, -34.0) - sw
    arm_r = sd_segment(gx, gy, 170.0, -226.0, 6.0, -34.0) - sw
    stem = sd_segment(gx, gy, 0.0, -44.0, 0.0, 224.0) - sw
    bar1 = sd_segment(gx, gy, -144.0, 26.0, 144.0, 26.0) - 42.0
    bar2 = sd_segment(gx, gy, -144.0, 110.0, 144.0, 110.0) - 42.0
    glyph = np.minimum.reduce([arm_l, arm_r, stem, bar1, bar2])
    mask = cover(glyph)

    # 左上方向的受光权重（0=右下背光，1=左上受光）
    light = np.clip(0.5 - (gx * 0.52 + gy * 0.86) / 620.0, 0.0, 1.0)
    # 沿左上→右下的渐变坐标（0=左上，1=右下）
    diag = np.clip((gx * 0.52 + gy * 0.86 + 300.0) / 600.0, 0.0, 1.0)

    # B1. 柔和落影：让玻璃符号轻轻浮在背景上（不重、不塑料）
    shadow = blur_mask(shift_mask(mask, 0.0, 18.0), 28.0)
    over(canvas, (0.01, 0.12, 0.40), shadow * 0.30)

    # B2. 极淡外晕：玻璃边缘对背景的柔光折射
    halo = blur_mask(mask, 22.0) * (1.0 - mask)
    over(canvas, (0.72, 0.93, 1.0), halo * 0.18)

    # B3. 玻璃本体：半透明冰蓝 → 乳白的斜向渐变（背景透出少许）
    body_hi = np.array([0.985, 0.998, 1.00], dtype=np.float32)
    body_mid = np.array([0.80, 0.945, 1.00], dtype=np.float32)
    body_lo = np.array([0.66, 0.88, 1.00], dtype=np.float32)
    d1 = smoothstep(0.0, 0.52, diag)[..., None]
    d2 = smoothstep(0.45, 1.0, diag)[..., None]
    body_rgb = ((body_hi * (1.0 - d1) + body_mid * d1) * (1.0 - d2) + body_lo * d2).astype(np.float32)
    body_alpha = mask * (0.93 - 0.16 * smoothstep(0.10, 0.95, diag))
    over(canvas, body_rgb, body_alpha)

    # B4. 圆润立体边缘：外缘亮线（受光侧更亮）
    rim = np.exp(-((glyph + 2.2) / 2.4) ** 2) * mask
    over(canvas, (1.0, 1.0, 1.0), rim * (0.26 + 0.64 * light))

    # B5. 玻璃厚度感：左上内缘柔和高光带（厚玻璃边缘的折射亮带）
    inner_hi = np.exp(-((glyph + 11.0) / 7.0) ** 2) * mask
    over(canvas, (0.98, 1.0, 1.0), inner_hi * (0.12 + 0.52 * light))

    # B6. 右下内缘冷色折射阴影（厚度阴影，压低背光侧）
    inner_lo = np.exp(-((glyph + 9.0) / 8.5) ** 2) * mask
    over(canvas, (0.16, 0.46, 0.95), inner_lo * (1.0 - light) * 0.44)

    # B6b. 笔画上表面的细长玻璃反光（沿两撇走向，左上受光侧）
    streak_mask = np.clip(
        cover(sd_segment(gx, gy, -146.0, -204.0, -18.0, -52.0) - 7.0, 2.2)
        + cover(sd_segment(gx, gy, 148.0, -202.0, 22.0, -56.0) - 6.0, 2.0) * 0.8,
        0.0, 1.0
    )
    streak_soft = blur_mask(streak_mask, 1.6)
    over(canvas, (1.0, 1.0, 1.0), streak_soft * mask * 0.42)

    # B6c. 横杠上沿的细高光（参考图里两道杠顶部都有亮边）
    bar_top1 = np.exp(-((gy - (26.0 - 42.0 + 8.0)) / 4.2) ** 2) * np.clip((136.0 - np.abs(gx)) / 20.0, 0.0, 1.0)
    bar_top2 = np.exp(-((gy - (110.0 - 42.0 + 8.0)) / 4.2) ** 2) * np.clip((136.0 - np.abs(gx)) / 20.0, 0.0, 1.0)
    over(canvas, (1.0, 1.0, 1.0), np.clip(bar_top1 + bar_top2, 0.0, 1.0) * mask * 0.24)

    # B7. 细腻玻璃高光：一条柔和的斜向反光（克制，不盖住符号）
    gloss = np.exp(-((gy + 122.0 + gx * 0.22) / 26.0) ** 2) * mask * 0.22
    over(canvas, (1.0, 1.0, 1.0), gloss)
    # 第二道更窄的冰蓝反光，落在下半部
    gloss2 = np.exp(-((gy - 66.0 + gx * 0.16) / 12.0) ** 2) * mask * 0.10
    over(canvas, (0.86, 0.97, 1.0), gloss2)

    # B8. 清透感：顶部边缘轻微冷白提亮
    top_boost = np.clip(-gy / 280.0, 0.0, 1.0) * mask * 0.08
    over(canvas, (1.0, 1.0, 1.0), top_boost)

    canvas = np.clip(canvas, 0.0, 1.0)
    down = canvas.reshape(SIZE, SS, SIZE, SS, 3).mean(axis=(1, 3))
    return (down * 255.0 + 0.5).astype(np.uint8)


# ----------------------------------------------------------------------------
# 预览图（仅供人工检查：原图 / 系统圆角遮罩 / 不同尺寸与深浅背景）
# ----------------------------------------------------------------------------

def write_preview(img, path):
    icon = Image.fromarray(img, mode="RGB")
    canvas = Image.new("RGB", (1560, 640), (242, 244, 248))
    dark = Image.new("RGB", (560, 640), (11, 15, 23))
    canvas.paste(dark, (1000, 0))

    raw = icon.resize((400, 400), Image.LANCZOS)
    canvas.paste(raw, (40, 120))

    def rounded(size, radius):
        im = icon.resize((size, size), Image.LANCZOS).convert("RGBA")
        mask = Image.new("L", (size * 4, size * 4), 0)
        from PIL import ImageDraw
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, size * 4 - 1, size * 4 - 1), radius=radius * 4, fill=255)
        mask = mask.resize((size, size), Image.LANCZOS)
        out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        out.paste(im, (0, 0), mask)
        return out

    canvas.paste(rounded(400, 92), (480, 120), rounded(400, 92))
    for size, x, y in [(160, 1060, 90), (120, 1260, 110), (96, 1420, 134)]:
        canvas.paste(rounded(size, int(size * 0.2237)), (x, y), rounded(size, int(size * 0.2237)))
    for size, x, y in [(160, 1060, 380), (80, 1260, 420), (60, 1380, 430), (40, 1470, 440)]:
        canvas.paste(rounded(size, int(size * 0.2237)), (x, y), rounded(size, int(size * 0.2237)))

    os.makedirs(os.path.dirname(path), exist_ok=True)
    canvas.save(path, "PNG")


def main():
    preview = "--preview" in sys.argv
    img = render_icon()
    os.makedirs(os.path.dirname(ICON_PATH), exist_ok=True)
    Image.fromarray(img, mode="RGB").save(ICON_PATH, format="PNG", optimize=True)
    print(f"AppIcon generated: {ICON_PATH} ({img.shape[1]}x{img.shape[0]} RGB, opaque)")
    if preview:
        write_preview(img, PREVIEW_PATH)
        print(f"Preview written: {PREVIEW_PATH}")


if __name__ == "__main__":
    main()
