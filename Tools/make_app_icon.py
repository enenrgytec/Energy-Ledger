#!/usr/bin/env python3
"""Energy Ledger App 图标生成器 —— Liquid Glass 风格（1024×1024，不透明 RGB PNG）。

设计要求：
- 蓝 / 冰蓝 / 青为主色调，玻璃质感：半透明层叠、光线折射、柔和高光、立体阴影；
- 核心图形：透明货币圆环 + 玻璃 ¥ 符号，后方叠一层倾斜的磨砂玻璃卡片（钱包隐喻）；
- 不使用 E 字母、不加多余文字、不预加圆角/白边/透明通道：整个方形铺满，由 iOS 系统套用圆角遮罩。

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


def ang_diff(a, b):
    return (a - b + math.pi) % (2.0 * math.pi) - math.pi


# ----------------------------------------------------------------------------
# 主体绘制
# ----------------------------------------------------------------------------

def render_icon():
    xs = (np.arange(W, dtype=np.float32) + 0.5) / SS
    ys = (np.arange(W, dtype=np.float32) + 0.5) / SS
    X, Y = np.meshgrid(xs, ys)
    cx = cy = 512.0

    # ---------- A. 背景：冰蓝 → 湖蓝 → 深蓝的斜向渐变 + 光晕 ----------
    t = np.clip((X * 0.42 + Y * 0.58) / 1024.0, 0.0, 1.0)
    c_top = np.array([0.36, 0.80, 1.00], dtype=np.float32)
    c_mid = np.array([0.09, 0.50, 0.98], dtype=np.float32)
    c_bot = np.array([0.02, 0.21, 0.66], dtype=np.float32)
    k1 = smoothstep(0.0, 0.58, t)[..., None]
    k2 = smoothstep(0.46, 1.0, t)[..., None]
    canvas = ((c_top * (1.0 - k1) + c_mid * k1) * (1.0 - k2) + c_bot * k2).astype(np.float32)

    # 左上冰蓝柔光（大面积折射光）
    d = np.hypot((X - 250.0) / 1024.0, (Y - 150.0) / 1024.0)
    canvas += (np.exp(-(d / 0.40) ** 2))[..., None] * np.array([0.15, 0.13, 0.09], dtype=np.float32)
    # 右下青色辉光
    d2 = np.hypot((X - 835.0) / 1024.0, (Y - 890.0) / 1024.0)
    canvas += (np.exp(-(d2 / 0.42) ** 2))[..., None] * np.array([0.00, 0.25, 0.24], dtype=np.float32)
    # 左下微弱湖青反射，平衡画面
    d3 = np.hypot((X - 130.0) / 1024.0, (Y - 900.0) / 1024.0)
    canvas += (np.exp(-(d3 / 0.34) ** 2))[..., None] * np.array([0.02, 0.14, 0.16], dtype=np.float32)
    # 斜向玻璃光带
    band = np.exp(-(((X * 0.62 + Y * 0.38) - 452.0) / 132.0) ** 2) * 0.06
    canvas += band[..., None] * np.array([0.78, 0.94, 1.0], dtype=np.float32)
    band2 = np.exp(-(((X * 0.62 + Y * 0.38) - 760.0) / 70.0) ** 2) * 0.035
    canvas += band2[..., None] * np.array([0.70, 0.92, 1.0], dtype=np.float32)
    # 轻微暗角，增加层次
    rv = np.hypot((X - cx) / 760.0, (Y - cy) / 760.0)
    canvas *= (1.0 - 0.18 * smoothstep(0.62, 1.08, rv))[..., None]
    # 极细颗粒，避免大面积渐变出现色带
    rng = np.random.default_rng(20261224)
    grain = rng.normal(0.0, 1.0, (SIZE, SIZE)).astype(np.float32)
    grain = np.repeat(np.repeat(grain, SS, axis=0), SS, axis=1)
    canvas += grain[..., None] * 0.0055

    # ---------- B. 后层：倾斜磨砂玻璃卡片（钱包隐喻） ----------
    ang = math.radians(-11.0)
    ca, sa = math.cos(ang), math.sin(ang)
    lx = (X - 512.0) * ca + (Y - 512.0) * sa
    ly = -(X - 512.0) * sa + (Y - 512.0) * ca
    card = sd_round_rect(lx, ly + 8.0, 334.0, 242.0, 106.0)
    card_mask = cover(card)
    # 卡片投影
    over(canvas, (0.01, 0.07, 0.22), blur_mask(shift_mask(card_mask, 0.0, 30.0), 42.0) * 0.32)
    # 玻璃填充：左上更厚更亮，右下更薄更透
    ct = np.clip(((lx / 668.0) + (ly / 484.0) + 1.0) * 0.5, 0.0, 1.0)
    over(canvas, (0.86, 0.96, 1.0), card_mask * (0.22 - 0.16 * smoothstep(0.12, 0.92, ct)))
    # 卡片内缘描边（左上亮、右下暗）
    g_card = np.clip(0.5 - (lx + ly) / 560.0, 0.0, 1.0)
    card_rim = np.exp(-((card + 2.4) / 2.4) ** 2) * card_mask
    over(canvas, (0.94, 0.995, 1.0), card_rim * (0.16 + 0.62 * g_card))
    # 卡片外缘柔光
    card_glow = np.exp(-((card + 1.0) / 3.4) ** 2) * (1.0 - card_mask)
    over(canvas, (0.62, 0.90, 1.0), card_glow * (0.10 + 0.30 * g_card))
    # 卡片内部斜向高光带
    sheen = np.exp(-((lx * 0.55 + ly * 0.85 + 190.0) / 46.0) ** 2) * card_mask * 0.10
    over(canvas, (0.95, 1.0, 1.0), sheen)

    # ---------- C. 透明货币圆环 ----------
    dx, dy = X - cx, Y - cy
    dist = np.hypot(dx, dy)
    R_OUT, R_IN = 318.0, 226.0
    ring_sdf = np.maximum(dist - R_OUT, R_IN - dist)
    ring_mask = cover(ring_sdf)
    # 圆环投影（让玻璃环悬浮起来）
    over(canvas, (0.01, 0.06, 0.20), blur_mask(shift_mask(ring_mask, 0.0, 26.0), 36.0) * 0.40)

    # 玻璃主体：沿左上→右下渐变着色，带半透明感
    light = np.clip(0.5 - (dx * 0.55 + dy * 0.85) / (R_OUT * 1.75), 0.0, 1.0)
    c_ring_hi = np.array([0.80, 0.97, 1.00], dtype=np.float32)
    c_ring_lo = np.array([0.05, 0.36, 0.90], dtype=np.float32)
    ring_rgb = c_ring_lo + (c_ring_hi - c_ring_lo) * light[..., None]
    over(canvas, ring_rgb, ring_mask * (0.56 + 0.30 * light))

    # 厚度方向的玻璃折射：外半部更亮，内缘略暗
    radial = np.clip((dist - R_IN) / (R_OUT - R_IN), 0.0, 1.0)
    thick = np.exp(-((radial - 0.36) / 0.12) ** 2) * ring_mask * (0.14 + 0.42 * light)
    over(canvas, (0.93, 0.995, 1.0), thick)

    # 锥形镜面高光（左上主高光 + 右下副高光）
    theta = np.arctan2(dy, dx)
    spec = np.exp(-(ang_diff(theta, -2.28) / 0.36) ** 2) * 1.0 \
        + np.exp(-(ang_diff(theta, 0.86) / 0.30) ** 2) * 0.52 \
        + np.exp(-(ang_diff(theta, -0.72) / 0.50) ** 2) * 0.16
    spec_mask = spec * ring_mask * smoothstep(0.04, 0.22, radial) * (1.0 - 0.55 * smoothstep(0.72, 1.0, radial))
    over(canvas, (0.98, 1.0, 1.0), np.clip(spec_mask * 0.86, 0.0, 1.0))

    # 外缘亮线
    outer_rim = np.exp(-((dist - R_OUT) / 3.0) ** 2)
    outer_gain = 0.26 + 0.60 * np.clip(0.5 - (dx * 0.5 + dy * 0.86) / (R_OUT * 1.55), 0.0, 1.0)
    over(canvas, (0.97, 1.0, 1.0), outer_rim * outer_gain * 0.96)

    # 内缘折射亮线（底部内缘更亮，像光穿过玻璃汇聚）
    inner_rim = np.exp(-((dist - R_IN) / 2.6) ** 2)
    inner_gain = 0.20 + 0.44 * np.clip(0.5 + (dx * 0.5 + dy * 0.86) / (R_OUT * 1.55), 0.0, 1.0)
    over(canvas, (0.82, 0.97, 1.0), inner_rim * inner_gain)

    # 环体底部焦散光斑
    caustic = ring_mask * np.exp(-((radial - 0.42) / 0.22) ** 2) \
        * smoothstep(0.10, 1.0, dy / R_OUT) * np.exp(-(ang_diff(theta, 1.15) / 0.55) ** 2) * 0.52
    over(canvas, (0.66, 0.93, 1.0), caustic)

    # ---------- D. 玻璃 ¥ 符号 ----------
    gx, gy = X - 512.0, Y - 508.0  # 视觉重心略上移
    sw = 23.0
    arm_l = sd_segment(gx, gy, -112.0, -138.0, 0.0, -8.0) - sw
    arm_r = sd_segment(gx, gy, 112.0, -138.0, 0.0, -8.0) - sw
    stem = sd_segment(gx, gy, 0.0, -8.0, 0.0, 138.0) - sw
    bar1 = sd_segment(gx, gy, -98.0, 24.0, 98.0, 24.0) - 21.0
    bar2 = sd_segment(gx, gy, -98.0, 86.0, 98.0, 86.0) - 21.0
    glyph = np.minimum.reduce([arm_l, arm_r, stem, bar1, bar2])
    glyph_mask = cover(glyph)

    # 投影 + 冷色外发光
    over(canvas, (0.01, 0.05, 0.16), blur_mask(shift_mask(glyph_mask, 0.0, 18.0), 24.0) * 0.46)
    over(canvas, (0.46, 0.86, 1.0), blur_mask(glyph_mask, 28.0) * 0.30)

    # 玻璃填充：顶部近白 → 底部冰蓝
    gt = np.clip((gy + 160.0) / 322.0, 0.0, 1.0)
    g_hi = np.array([1.00, 1.00, 1.00], dtype=np.float32)
    g_lo = np.array([0.80, 0.96, 1.00], dtype=np.float32)
    g_rgb = g_hi + (g_lo - g_hi) * smoothstep(0.20, 1.0, gt)[..., None]
    over(canvas, g_rgb, glyph_mask * 0.985)
    # 玻璃边缘亮线：让 ¥ 看起来是一块有厚度的玻璃而不是平涂
    glyph_rim = np.exp(-((glyph + 1.4) / 1.8) ** 2) * glyph_mask
    over(canvas, (1.0, 1.0, 1.0), glyph_rim * (0.28 + 0.42 * np.clip(0.5 - (gx * 0.45 + gy * 0.86) / 210.0, 0.0, 1.0)))

    # 倒角：左上内缘高光、右下内缘冷色阴影
    dir_tl = np.clip(0.5 - (gx * 0.45 + gy * 0.86) / 195.0, 0.0, 1.0)
    inner_top = np.exp(-((glyph + 5.0) / 3.8) ** 2) * glyph_mask
    over(canvas, (1.0, 1.0, 1.0), inner_top * (0.22 + 0.58 * dir_tl))
    dir_br = np.clip(0.5 + (gx * 0.35 + gy * 0.86) / 195.0, 0.0, 1.0)
    inner_bottom = np.exp(-((glyph + 3.2) / 6.0) ** 2) * glyph_mask
    over(canvas, (0.40, 0.76, 1.0), inner_bottom * dir_br * 0.46)

    # 符号表面斜向光泽
    gloss = np.exp(-((gy + 96.0 + gx * 0.20) / 28.0) ** 2) * glyph_mask * 0.34
    over(canvas, (1.0, 1.0, 1.0), gloss)

    # ---------- E. 高光星芒 ----------
    def sparkle(sx, sy, r, strength):
        star = np.exp(-((X - sx) / (r * 0.15)) ** 2) * np.exp(-(np.abs(Y - sy) / (r * 0.55)) ** 1.35) \
            + np.exp(-((Y - sy) / (r * 0.15)) ** 2) * np.exp(-(np.abs(X - sx) / (r * 0.55)) ** 1.35)
        halo = np.exp(-(np.hypot(X - sx, Y - sy) / (r * 0.46)) ** 2) * 0.55
        over(canvas, (0.97, 1.0, 1.0), np.clip((star * 0.86 + halo) * strength, 0.0, 1.0))

    sparkle(512.0 - 208.0, 512.0 - 244.0, 34.0, 0.98)
    sparkle(512.0 + 240.0, 512.0 + 138.0, 21.0, 0.82)

    # ---------- F. 顶部整体柔光 + 下采样输出 ----------
    d_top = np.hypot((X - 320.0) / 1024.0, (Y - 150.0) / 1024.0)
    canvas += (np.exp(-(d_top / 0.36) ** 2) * 0.05)[..., None] * np.array([1.0, 1.0, 1.0], dtype=np.float32)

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

    shadow = Image.new("RGBA", (400, 400), (0, 0, 0, 0))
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
