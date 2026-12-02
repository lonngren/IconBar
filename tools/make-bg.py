#!/usr/bin/env python3
"""生成 IconBar 的 DMG 安装窗口背景图，支持多种箭头样式。

输出：build/dmg-bg.png（540x320，与 make-dmg.sh 的窗口尺寸匹配）

用法：
    python3 tools/make-bg.py                 # 默认版本 1.0.0，经典实心箭头
    python3 tools/make-bg.py 1.1.0           # 指定版本号
    python3 tools/make-bg.py 1.1.0 thin      # 指定版本 + 细线箭头
    python3 tools/make-bg.py --style curve   # 用 --style 指定箭头样式

可用箭头样式（style）：
    solid  经典实心箭头（默认）
    thin   细线箭头
    curve  弧形拖拽箭头
    dash   虚线箭头
    dot    带圆点箭头
"""
import sys
from PIL import Image, ImageDraw, ImageFont

# ---- 解析参数 ----
VERSION = "1.0.0"
STYLE = "solid"

args = [a for a in sys.argv[1:]]
if "--style" in args:
    i = args.index("--style")
    if i + 1 < len(args):
        STYLE = args[i + 1]
        args = args[:i] + args[i + 2:]
    else:
        args.remove("--style")
if args and not args[0].startswith("--"):
    VERSION = args[0]
if args and len(args) >= 2 and not args[1].startswith("--"):
    STYLE = args[1]

# ---- 基础参数 ----
W, H = 540, 320
img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
d = ImageDraw.Draw(img)

# 浅灰蓝渐变背景
for y in range(H):
    t = y / H
    d.line([(0, y), (W, y)], fill=(int(245 - 18 * t), int(247 - 20 * t), int(250 - 26 * t), 255))

CN_FONT = "/System/Library/Fonts/Hiragino Sans GB.ttc"
EN_FONT = "/System/Library/Fonts/HelveticaNeue.ttc"
title_font = ImageFont.truetype(EN_FONT, 30)
sub_font = ImageFont.truetype(CN_FONT, 15)
tip_font = ImageFont.truetype(EN_FONT, 12)

AC = (90, 95, 108, 255)   # 箭头主色
AC_SOFT = (150, 155, 165, 255)  # 柔和色

# ---- 绘制标题与提示 ----
d.text((W // 2, 50), "IconBar", font=title_font, fill=(40, 42, 48, 255), anchor="mm")
d.text((W // 2, 84), "将应用拖到 Applications 文件夹以完成安装", font=sub_font, fill=(118, 122, 130, 255), anchor="mm")

# ---- 箭头绘制（中心 cx,cy = 270,172）----
cx, cy = W // 2, 172

def arrow_head(d, x, y, color, size=20):
    """在 (x,y) 处画一个朝右的实心三角形箭头尖。"""
    d.polygon([(x, y), (x - size, y - size), (x - size, y + size)], fill=color)


if STYLE == "solid":
    # 经典实心：粗横线 + 实心三角尖
    d.line([(cx - 45, cy), (cx + 45, cy)], fill=AC, width=6)
    arrow_head(d, cx + 45, cy, AC, 24)

elif STYLE == "thin":
    # 细线：细横线 + 细三角尖（无填充）
    d.line([(cx - 45, cy), (cx + 42, cy)], fill=AC, width=2)
    d.polygon([(cx + 45, cy), (cx + 23, cy - 18), (cx + 23, cy + 18)],
              outline=AC, fill=(245, 247, 250, 255))

elif STYLE == "curve":
    # 弧形：一条下弯的弧线，末端箭头尖
    pts = []
    for i in range(41):
        t = i / 40
        x = cx - 55 + t * 100
        y = cy + 28 * (1 - (2 * t - 1) ** 2)  # 下弯弧线（中间下坠）
        pts.append((x, y))
    d.line(pts, fill=AC, width=5, joint="curve")
    # 末端箭头
    ex, ey = pts[-1]
    d.polygon([(ex + 2, ey), (ex - 20, ey - 18), (ex - 20, ey + 18)], fill=AC)

elif STYLE == "dash":
    # 虚线：短横线虚线 + 实心三角尖
    dash_len, gap = 12, 8
    x = cx - 45
    end = cx + 42
    while x < end:
        d.line([(x, cy), (min(x + dash_len, end), cy)], fill=AC, width=5)
        x += dash_len + gap
    arrow_head(d, cx + 45, cy, AC, 24)

elif STYLE == "dot":
    # 带圆点：起点实心圆点 + 细线 + 实心三角尖
    d.ellipse([cx - 52, cy - 10, cx - 32, cy + 10], fill=AC)
    d.line([(cx - 32, cy), (cx + 42, cy)], fill=AC, width=5)
    arrow_head(d, cx + 45, cy, AC, 24)

else:
    print(f"⚠️  未知样式 '{STYLE}'，回退到 solid")
    d.line([(cx - 45, cy), (cx + 45, cy)], fill=AC, width=6)
    arrow_head(d, cx + 45, cy, AC, 24)
    STYLE = "solid"

# ---- 底部版本号 ----
d.text((W // 2, 300), f"IconBar  v{VERSION}", font=tip_font, fill=(150, 154, 162, 255), anchor="mm")

img.save("build/dmg-bg.png")
print(f"✅ 背景图已生成: build/dmg-bg.png ({W}x{H}, v{VERSION}, 样式: {STYLE})")
