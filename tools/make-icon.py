#!/usr/bin/env python3
"""生成 IconBar 应用图标：白底 + 黑色双箭头 logo，全套 macOS 分辨率。

保留原版双左箭头（«）图形，将蓝紫渐变底换成干净白底，logo 改为深炭黑，
并加上柔和浅灰描边与轻微阴影，让白底在浅色壁纸 / Finder 白色背景上仍有边界。

用法：
    python3 tools/make-icon.py
    python3 tools/make-icon.py --preview   # 额外输出预览拼图到 build/

源文件（按优先级）：
    tools/icon-master/logo-mask.png
    tools/icon-master/shape-mask.png
        已提取的 1024 遮罩（首次运行后自动写出，之后以此为准）。
    tools/icon-master/source-gradient-1024.png
        原版蓝紫渐变 1024 图标，仅在遮罩尚未生成时用于提取。
"""
from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
MASTER_DIR = ROOT / "tools" / "icon-master"
LOGO_MASK_PATH = MASTER_DIR / "logo-mask.png"
SHAPE_MASK_PATH = MASTER_DIR / "shape-mask.png"
SOURCE_PATH = MASTER_DIR / "source-gradient-1024.png"

APPICON_DIR = ROOT / "IconBar" / "Assets.xcassets" / "AppIcon.appiconset"
ICONSET_DIR = ROOT / "Assets" / "icon.iconset"
ICNS_PATH = ROOT / "Assets" / "IconBar.icns"

# iconutil / AppIcon 需要的全部尺寸（文件名 -> 像素边长）
ICON_FILES = {
    "icon_16x16.png": 16,
    "icon_16x16@2x.png": 32,
    "icon_32x32.png": 32,
    "icon_32x32@2x.png": 64,
    "icon_128x128.png": 128,
    "icon_128x128@2x.png": 256,
    "icon_256x256.png": 256,
    "icon_256x256@2x.png": 512,
    "icon_512x512.png": 512,
    "icon_512x512@2x.png": 1024,
}

BG = np.array([255, 255, 255], dtype=np.float32)
LOGO_COLOR = np.array([17, 17, 17], dtype=np.float32)  # #111111 深炭黑
STROKE_COLOR = np.array([210, 210, 214], dtype=np.float32)  # 浅灰描边
SHADOW_COLOR = np.array([120, 120, 126], dtype=np.float32)


def extract_masks_from_source(src_path: Path) -> tuple[np.ndarray, np.ndarray]:
    """从原版渐变图标提取 logo 与圆角矩形遮罩（0..1 float，1024x1024）。"""
    im = Image.open(src_path).convert("RGBA")
    if im.size != (1024, 1024):
        im = im.resize((1024, 1024), Image.Resampling.LANCZOS)
    a = np.array(im).astype(np.float32)
    rgb, alpha = a[:, :, :3], a[:, :, 3]
    mn = rgb.min(axis=2)
    # 原版 logo 为近白，背景为蓝紫（min 通道约 90-150）
    logo = np.clip((mn - 155.0) / (250.0 - 155.0), 0, 1)
    logo = logo * logo * (3 - 2 * logo)  # smoothstep，边缘更利落
    logo *= np.clip(alpha / 255.0, 0, 1)
    shape = np.clip(alpha / 255.0, 0, 1)
    return logo, shape


def load_masks() -> tuple[np.ndarray, np.ndarray]:
    MASTER_DIR.mkdir(parents=True, exist_ok=True)
    if LOGO_MASK_PATH.exists() and SHAPE_MASK_PATH.exists():
        logo_im = Image.open(LOGO_MASK_PATH).convert("L")
        shape_im = Image.open(SHAPE_MASK_PATH).convert("L")
        if logo_im.size != (1024, 1024):
            logo_im = logo_im.resize((1024, 1024), Image.Resampling.LANCZOS)
        if shape_im.size != (1024, 1024):
            shape_im = shape_im.resize((1024, 1024), Image.Resampling.LANCZOS)
        logo = np.array(logo_im).astype(np.float32) / 255.0
        shape = np.array(shape_im).astype(np.float32) / 255.0
        return logo, shape

    if not SOURCE_PATH.exists():
        sys.exit(
            f"缺少图标源文件：请提供 {SOURCE_PATH} 或 {LOGO_MASK_PATH} + {SHAPE_MASK_PATH}"
        )

    logo, shape = extract_masks_from_source(SOURCE_PATH)
    Image.fromarray((np.clip(logo, 0, 1) * 255).astype(np.uint8), "L").save(LOGO_MASK_PATH)
    Image.fromarray((np.clip(shape, 0, 1) * 255).astype(np.uint8), "L").save(SHAPE_MASK_PATH)
    print(f"  已从源图提取并保存遮罩：{LOGO_MASK_PATH.name}, {SHAPE_MASK_PATH.name}")
    return logo, shape


def resize_mask(mask: np.ndarray, size: int, sharpen: bool = False) -> np.ndarray:
    img = Image.fromarray((np.clip(mask, 0, 1) * 255).astype(np.uint8), mode="L")
    img = img.resize((size, size), Image.Resampling.LANCZOS)
    if sharpen:
        img = img.filter(ImageFilter.UnsharpMask(radius=0.55, percent=110, threshold=1))
    return np.array(img).astype(np.float32) / 255.0


def over(dst: np.ndarray, src_rgb: np.ndarray, src_a: np.ndarray) -> np.ndarray:
    """将 src（rgb 0..255，alpha 0..1）叠到 dst（RGBA，alpha 0..1）上。"""
    out = np.empty_like(dst)
    da = dst[:, :, 3]
    oa = src_a + da * (1.0 - src_a)
    for c in range(3):
        out[:, :, c] = np.where(
            oa > 1e-6,
            (src_rgb[:, :, c] * src_a + dst[:, :, c] * da * (1.0 - src_a))
            / np.maximum(oa, 1e-6),
            0,
        )
    out[:, :, 3] = oa
    return out


def render(size: int, logo: np.ndarray, shape: np.ndarray) -> Image.Image:
    L = resize_mask(logo, size, sharpen=(size <= 64))
    if size <= 32:
        # 轻微提高对比，不膨胀，以免 16/32px 时两个箭头粘在一起
        L = np.clip((L - 0.18) / 0.72, 0, 1)
        L = L * L * (3 - 2 * L)
    S = resize_mask(shape, size, sharpen=False)

    if size <= 32:
        sw, do_shadow = 1.0, False
    elif size <= 64:
        sw, do_shadow = 1.2, True
    elif size <= 128:
        sw, do_shadow = 1.6, True
    else:
        sw, do_shadow = max(2.0, size * 5.5 / 1024.0), True

    shape_p = Image.fromarray((np.clip(S, 0, 1) * 255).astype(np.uint8), "L")
    k = max(3, int(round(sw * 2)) | 1)
    eroded = shape_p.filter(ImageFilter.MinFilter(k))
    blur_r = 0.35 if size <= 32 else max(0.35, sw * 0.22)
    eroded = eroded.filter(ImageFilter.GaussianBlur(radius=blur_r))
    E = np.array(eroded).astype(np.float32) / 255.0
    ring = np.clip(S - E, 0, 1)
    yy = np.linspace(0, 1, size)[:, None]
    ring_w = np.clip(ring * (0.85 + 0.25 * yy), 0, 1)
    if size <= 32:
        ring_w = np.clip(ring * 1.0, 0, 1)

    canvas = np.zeros((size, size, 4), dtype=np.float32)
    if do_shadow:
        sh_off = max(0.5, size * 2.5 / 1024.0)
        sh_blur = max(0.7, size * 7.0 / 1024.0)
        sh_img = shape_p.transform(
            shape_p.size,
            Image.AFFINE,
            (1, 0, 0, 0, 1, -sh_off),
            resample=Image.Resampling.BILINEAR,
        )
        sh_img = sh_img.filter(ImageFilter.GaussianBlur(radius=sh_blur))
        SH = np.array(sh_img).astype(np.float32) / 255.0
        SH = SH * (1.0 - np.clip(S * 1.05, 0, 1))
        sh_a = np.clip(SH * (0.18 if size >= 128 else 0.14), 0, 1)
        src_rgb = np.dstack(
            [np.full((size, size), SHADOW_COLOR[i], dtype=np.float32) for i in range(3)]
        )
        canvas = over(canvas, src_rgb, sh_a)

    body_rgb = (
        BG[None, None, :] * (1 - ring_w)[:, :, None]
        + STROKE_COLOR[None, None, :] * ring_w[:, :, None]
    )
    body_rgb = body_rgb * (1 - L)[:, :, None] + LOGO_COLOR[None, None, :] * L[:, :, None]
    canvas = over(canvas, body_rgb, S)

    out = np.empty((size, size, 4), dtype=np.uint8)
    out[:, :, :3] = np.round(np.clip(canvas[:, :, :3], 0, 255)).astype(np.uint8)
    out[:, :, 3] = np.round(np.clip(canvas[:, :, 3], 0, 1) * 255).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def write_iconset(dest: Path, cache: dict[int, Image.Image]) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    for name, size in ICON_FILES.items():
        cache[size].save(dest / name, format="PNG")
    print(f"  已写入 {dest}（{len(ICON_FILES)} 个 PNG）")


def build_icns(iconset: Path, icns: Path) -> None:
    # iconutil 会读取 iconset 目录，输出 .icns
    icns.parent.mkdir(parents=True, exist_ok=True)
    tmp = icns.with_suffix(".new.icns")
    subprocess.run(
        ["iconutil", "-c", "icns", "-o", str(tmp), str(iconset)],
        check=True,
    )
    tmp.replace(icns)
    print(f"  已生成 {icns}")


def write_preview(cache: dict[int, Image.Image], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    W, H = 1500, 1100
    canvas = Image.new("RGBA", (W, H), (255, 255, 255, 255))
    d = ImageDraw.Draw(canvas)
    d.rectangle([0, 0, 1500, 80], fill=(40, 40, 44, 255))
    d.text((40, 28), "IconBar  white + black logo  preview", fill=(255, 255, 255, 255))

    d.text((40, 100), "On white", fill=(0, 0, 0, 255))
    x = 40
    for s in (16, 32, 64, 128, 256, 512):
        im = cache[s]
        canvas.paste(im, (x, 130 + (256 - min(s, 256)) // 2), im)
        x += max(min(s, 256), 40) + 24

    y0 = 480
    d.rectangle([0, y0, 1500, y0 + 280], fill=(242, 242, 247, 255))
    d.text((40, y0 + 10), "On Finder light gray #F2F2F7", fill=(0, 0, 0, 255))
    x = 40
    for s in (16, 32, 64, 128, 256):
        im = cache[s]
        canvas.paste(im, (x, y0 + 30 + (256 - s) // 2), im)
        x += max(s, 40) + 24

    y0 = 780

    def checker(box, cell=10):
        x0, y0_, x1, y1 = box
        for y in range(y0_, y1, cell):
            for x in range(x0, x1, cell):
                fill = (230, 230, 230, 255) if ((x // cell) + (y // cell)) % 2 == 0 else (255, 255, 255, 255)
                d.rectangle([x, y, min(x + cell, x1), min(y + cell, y1)], fill=fill)

    checker((0, y0, 750, 1100), 10)
    d.text((40, y0 + 8), "On checker (transparency)", fill=(0, 0, 0, 255))
    x = 40
    for s in (16, 32, 64, 128):
        im = cache[s]
        canvas.paste(im, (x, y0 + 40 + (128 - s) // 2), im)
        x += max(s, 40) + 20

    d.rectangle([750, y0, 1500, 1100], fill=(28, 28, 30, 255))
    d.text((770, y0 + 8), "On dark", fill=(255, 255, 255, 255))
    x = 770
    for s in (16, 32, 64, 128, 256):
        im = cache[s]
        canvas.paste(im, (x, y0 + 20 + (256 - s) // 2), im)
        x += max(s, 40) + 16

    canvas.save(path)
    print(f"  已写出预览：{path}")


def main() -> None:
    parser = argparse.ArgumentParser(description="生成 IconBar 白底黑 logo 应用图标")
    parser.add_argument("--preview", action="store_true", help="额外输出预览拼图")
    args = parser.parse_args()

    print("==> 加载 logo / 外形遮罩")
    logo, shape = load_masks()

    print("==> 渲染各尺寸")
    cache: dict[int, Image.Image] = {}
    for size in sorted(set(ICON_FILES.values())):
        cache[size] = render(size, logo, shape)
        print(f"  {size}x{size}")

    print("==> 写入 AppIcon.appiconset 与 Assets/icon.iconset")
    write_iconset(APPICON_DIR, cache)
    write_iconset(ICONSET_DIR, cache)

    print("==> 生成 Assets/IconBar.icns")
    build_icns(ICONSET_DIR, ICNS_PATH)

    # 512 预览方便检查
    preview_512 = ROOT / "build" / "icon-512-white-black.png"
    preview_512.parent.mkdir(parents=True, exist_ok=True)
    cache[512].save(preview_512)
    print(f"  已写出 512 预览：{preview_512}")

    if args.preview:
        write_preview(cache, ROOT / "build" / "icon-style-preview-white-black.png")

    print("✅ 图标已更新（白底 + 黑色双箭头）")


if __name__ == "__main__":
    main()
