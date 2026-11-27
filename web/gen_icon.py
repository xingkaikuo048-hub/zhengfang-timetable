import os
import sys

from PIL import Image, ImageDraw

S = 4                      # 超采样倍数
W = 512                    # 逻辑尺寸
OUT = sys.argv[1] if len(sys.argv) > 1 else "."
BLUE = "#2f6fed"
WHITE = "#ffffff"
GRID = "#e9ecf2"
BLOCKS = ["#e8a45e", "#6cb37a", "#9b7fd4", "#5fb8b0", "#e8907a"]


def draw_icon(with_bg_round=True, content_scale=1.0):
    img = Image.new("RGBA", (W * S, W * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    if with_bg_round:
        d.rounded_rectangle([0, 0, W * S, W * S], radius=116 * S, fill=BLUE)
    else:
        d.rectangle([0, 0, W * S, W * S], fill=BLUE)

    # 内容整体缩放（maskable 图标要留安全边距）
    def sc(v, center=256.0):
        return (v - center) * content_scale + center

    card = [sc(92), sc(104), sc(420), sc(408)]
    d.rounded_rectangle([c * S for c in card], radius=44 * S * content_scale, fill=WHITE)

    cx0, cy0, cx1, cy1 = card
    inner = [cx0 + 12 * content_scale, cy0 + 14 * content_scale,
             cx1 - 12 * content_scale, cy1 - 14 * content_scale]

    for i in range(1, 3):
        x = inner[0] + (inner[2] - inner[0]) * i / 3
        d.line([x * S, inner[1] * S, x * S, inner[3] * S],
               fill=GRID, width=max(1, int(3 * S * content_scale)))
    for j in range(1, 3):
        y = inner[1] + (inner[3] - inner[1]) * j / 3
        d.line([inner[0] * S, y * S, inner[2] * S, y * S],
               fill=GRID, width=max(1, int(3 * S * content_scale)))
    return img, d, inner, content_scale


def paint_blocks(img, d, inner, scale):
    cw = (inner[2] - inner[0]) / 3
    ch = (inner[3] - inner[1]) / 3
    pad = 6 * scale
    layout = [(0, 0, 1, 0), (1, 0, 2, 1), (2, 1, 1, 2), (0, 2, 1, 3)]
    for col, row, span, ci in layout:
        x0 = inner[0] + col * cw + pad
        y0 = inner[1] + row * ch + pad
        x1 = inner[0] + (col + 1) * cw - pad
        y1 = inner[1] + (row + span) * ch - pad
        d.rounded_rectangle([x0 * S, y0 * S, x1 * S, y1 * S],
                            radius=14 * S * scale, fill=BLOCKS[ci])
    return img


# 普通图标：圆角、透明外角
img, d, inner, k = draw_icon(True, 1.0)
img = paint_blocks(img, d, inner, k)
big = img.resize((W, W), Image.LANCZOS)
big.save(os.path.join(OUT, "icon-512.png"))
big.resize((192, 192), Image.LANCZOS).save(os.path.join(OUT, "icon-192.png"))
big.resize((180, 180), Image.LANCZOS).save(os.path.join(OUT, "icon-180.png"))

# maskable：满底色，内容缩到 78%
img2, d2, inner2, k2 = draw_icon(False, 0.78)
img2 = paint_blocks(img2, d2, inner2, k2)
img2.resize((W, W), Image.LANCZOS).save(os.path.join(OUT, "icon-512-maskable.png"))

print("生成完成：icon-192/512/180/512-maskable.png ->", OUT)
