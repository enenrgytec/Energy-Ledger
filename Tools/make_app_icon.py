#!/usr/bin/env python3
"""Energy Ledger App 图标生成器 —— 历史脚本（2.5.1 起已停用，仅作裁剪算法留档）。

⚠️ 当前正式图标：用户提供的 Xcode 图标资产包
   EnergyLedger/Resources/Assets.xcassets/AppIcon.appiconset/EnergyLedger_AppIcon_1024.png
   + Contents.json（1024×1024 不透明 RGB，861,237 字节）。请勿运行本脚本覆盖它。

历史说明（2.5 参考图裁剪版，1024×1024，不透明 RGB PNG）：
2.5 要求（用户指示「直接裁剪这张图当图标」）：
- 源图：Tools/assets/appicon_reference.png（用户提供的液态玻璃风格人民币图标，1254×1254 RGB）；
- 只保留玻璃圆角方块本体（裁掉四周浅色背景与外部发光，边界见 CROP_BOX），
  再缩放到 1024×1024 完整正方形；
- 参考图自带的圆角比 iOS 系统圆角更大，裁切后四角会露出原浅色背景；
  因此对「与画布边缘连通的浅色背景（含白色外缘）」做径向镜像填充，
  把玻璃本体颜色延续到四角，避免安装后出现白角/白边；
- 不预加系统圆角遮罩、无透明通道、无白边，由 iOS 圆角遮罩裁切；
- 主体仍是参考图里的单个玻璃质感 ¥，无新增元素、无文字。

依赖 numpy + Pillow（仅生成阶段使用，运行时工程不含任何依赖）：
    python Tools/make_app_icon.py            # 生成 AppIcon.png
    python Tools/make_app_icon.py --preview  # 额外输出 build/appicon_preview.png 供人工核对
"""
import os
import sys
from collections import deque

import numpy as np
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REFERENCE_PATH = os.path.join(ROOT, "Tools", "assets", "appicon_reference.png")
ICON_PATH = os.path.join(
    ROOT, "EnergyLedger", "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png"
)
PREVIEW_PATH = os.path.join(ROOT, "build", "appicon_preview.png")

SIZE = 1024
# 参考图中玻璃方块的实测外沿（1254×1254 坐标系）：左 75、上 65、右 1175、下 1190
CROP_BOX = (75, 65, 1175, 1190)
# 仅在与画布四角相邻的区域做背景填充，保留直边上的原始玻璃高光与倒角
CORNER_ZONE = 320
# 判定为「浅色背景/白色外缘」的阈值
LIGHT_MIN_CHANNEL = 200
LIGHT_MAX_CHROMA = 45


def _corner_mask(rgb):
    """与画布边缘连通的浅色像素（原图背景 + 白色外缘高光）为 True。"""
    a = rgb.astype(np.int32)
    mn = a.min(axis=2)
    mx = a.max(axis=2)
    cand = (mn > LIGHT_MIN_CHANNEL) & ((mx - mn) < LIGHT_MAX_CHROMA)
    h, w = cand.shape
    outside = np.zeros((h, w), dtype=bool)
    queue = deque()
    for x in range(w):
        for y in (0, h - 1):
            if cand[y, x] and not outside[y, x]:
                outside[y, x] = True
                queue.append((y, x))
    for y in range(h):
        for x in (0, w - 1):
            if cand[y, x] and not outside[y, x]:
                outside[y, x] = True
                queue.append((y, x))
    while queue:
        y, x = queue.popleft()
        for ny, nx in ((y - 1, x), (y + 1, x), (y, x - 1), (y, x + 1)):
            if 0 <= ny < h and 0 <= nx < w and cand[ny, nx] and not outside[ny, nx]:
                outside[ny, nx] = True
                queue.append((ny, nx))
    return outside


def crop_icon():
    """把参考图裁剪为满幅 1024² 图标并处理四角背景。"""
    src = Image.open(REFERENCE_PATH).convert("RGB")
    crop = src.crop(CROP_BOX).resize((SIZE, SIZE), Image.LANCZOS)
    rgb = np.asarray(crop).astype(np.int32)
    h, w, _ = rgb.shape

    outside = _corner_mask(rgb)
    yy, xx = np.mgrid[0:h, 0:w]
    corner_zone = ((xx < CORNER_ZONE) | (xx > w - 1 - CORNER_ZONE)) & (
        (yy < CORNER_ZONE) | (yy > h - 1 - CORNER_ZONE)
    )
    fill = outside & corner_zone

    cx, cy = (w - 1) / 2.0, (h - 1) / 2.0
    angles = np.linspace(0.0, 2.0 * np.pi, 1440, endpoint=False)
    radii = np.arange(0, SIZE * 0.73, 0.5)
    boundary = np.zeros(len(angles))
    for i, theta in enumerate(angles):
        xs = np.clip(np.round(cx + radii * np.cos(theta)).astype(int), 0, w - 1)
        ys = np.clip(np.round(cy + radii * np.sin(theta)).astype(int), 0, h - 1)
        inside = ~outside[ys, xs]
        good = np.where(inside)[0]
        boundary[i] = radii[good.max()] if len(good) else 0.0

    theta = np.arctan2(yy - cy, xx - cx) % (2.0 * np.pi)
    radius = np.hypot(xx - cx, yy - cy)
    pos = theta / (2.0 * np.pi) * len(angles)
    lo = np.floor(pos).astype(int) % len(angles)
    hi = (lo + 1) % len(angles)
    frac = pos - np.floor(pos)
    limit = boundary[lo] * (1.0 - frac) + boundary[hi] * frac
    mirror = np.clip(2.0 * (limit - 2.0) - radius, 0.0, None)
    sx = np.clip(np.round(cx + mirror * np.cos(theta)).astype(int), 0, w - 1)
    sy = np.clip(np.round(cy + mirror * np.sin(theta)).astype(int), 0, h - 1)

    out = rgb.copy()
    out[fill] = rgb[sy[fill], sx[fill]]
    return np.clip(out, 0, 255).astype(np.uint8)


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
    img = crop_icon()
    os.makedirs(os.path.dirname(ICON_PATH), exist_ok=True)
    Image.fromarray(img, mode="RGB").save(ICON_PATH, format="PNG", optimize=True)
    print(f"AppIcon generated: {ICON_PATH} ({img.shape[1]}x{img.shape[0]} RGB, opaque)")
    if preview:
        write_preview(img, PREVIEW_PATH)
        print(f"Preview written: {PREVIEW_PATH}")


if __name__ == "__main__":
    main()
