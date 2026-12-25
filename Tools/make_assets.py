#!/usr/bin/env python3
"""生成 Assets.xcassets 的颜色集；AppIcon 委托给 make_app_icon.py（Liquid Glass，需要 Pillow + numpy）。"""
import json
import math
import os
import struct
import zlib

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "EnergyLedger", "Resources", "Assets.xcassets")


def hex_rgb(value):
    value = value.lstrip("#")
    return tuple(int(value[i:i + 2], 16) / 255.0 for i in (0, 2, 4))


def color_set(light, dark=None, name=""):
    def comp(h):
        r, g, b = hex_rgb(h)
        return {"alpha": "1.000", "blue": f"{b:.6f}", "green": f"{g:.6f}", "red": f"{r:.6f}"}

    # Xcode 规范：Any（浅色）在前，Dark 在后；顺序颠倒会导致深色外观匹配异常
    colors = [{"color": {"color-space": "srgb", "components": comp(light)}}]
    if dark:
        colors.append({
            "appearances": [{"appearance": "luminosity", "value": "dark"}],
            "color": {"color-space": "srgb", "components": comp(dark)}
        })
    return {"colors": colors, "info": {"author": "xcode", "version": 1}}


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=2)
        f.write("\n")


def make_png(path, size, pixel_fn):
    raw = bytearray()
    for y in range(size):
        raw.append(0)
        for x in range(size):
            raw.extend(pixel_fn(x, y, size))
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def main():
    write_json(os.path.join(ASSETS, "Contents.json"), {
        "info": {"author": "xcode", "version": 1}
    })
    colors = {
        "EnergyBlue": ("#0A84FF", "#409CFF"),
        "EnergyBlueSoft": ("#E8F2FF", "#1C2C44"),
        "ExpenseRed": ("#E34850", "#FF6961"),
        "IncomeGreen": ("#248A3D", "#30D158"),
        "AppBackground": ("#F5F7FA", "#0B0F17"),
        "CardBackground": ("#FFFFFF", "#1C2230"),
        "PrimaryText": ("#1C1C1E", "#F5F5F7"),
        "SecondaryText": ("#6E6E73", "#A1A1A6"),
        "Separator": ("#E5E7EB", "#2C3342")
    }
    # 关键：资源目录必须有 Contents.json，否则 actool 会跳过整个 Colors 文件夹，
    # 导致 Color("...") 解析为透明，页面文字/图标/图表全部不可见。
    write_json(os.path.join(ASSETS, "Colors", "Contents.json"), {
        "info": {"author": "xcode", "version": 1}
    })
    for name, (light, dark) in colors.items():
        write_json(os.path.join(ASSETS, "Colors", f"{name}.colorset", "Contents.json"),
                   color_set(light, dark, name))

    icon_dir = os.path.join(ASSETS, "AppIcon.appiconset")
    # App 图标由 Liquid Glass 生成器绘制（1024×1024 不透明 RGB PNG，无透明通道/无预加圆角）。
    from make_app_icon import ICON_PATH, render_icon
    img = render_icon()
    Image.fromarray(img, mode="RGB").save(ICON_PATH, format="PNG", optimize=True)
    write_json(os.path.join(icon_dir, "Contents.json"), {
        "images": [{
            "filename": "AppIcon.png",
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024"
        }],
        "info": {"author": "xcode", "version": 1}
    })
    print("Assets generated:", len(colors), "color sets + AppIcon.png (Liquid Glass)")


if __name__ == "__main__":
    main()
