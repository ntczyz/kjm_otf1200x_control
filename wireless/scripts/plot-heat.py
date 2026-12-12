#!/usr/bin/env python3
"""Draw a heating-test chart from the CSV using Pillow (no matplotlib needed)."""
import csv
import sys
import os
from PIL import Image, ImageDraw, ImageFont

CSV = sys.argv[1] if len(sys.argv) > 1 else None
OUT = sys.argv[2] if len(sys.argv) > 2 else None
if not CSV or not os.path.exists(CSV):
    print('csv not found'); sys.exit(1)
if not OUT:
    OUT = os.path.splitext(CSV)[0] + '.png'

# ---- load ----
t, pv, sv, mv = [], [], [], []
with open(CSV, 'r', encoding='utf-8', errors='replace') as f:
    r = csv.DictReader(f)
    for row in r:
        try:
            t.append(float(row['elapsed_s']))
            pv.append(float(row['PV_C']))
            sv.append(float(row['SV_C']))
            mv.append(float(row['MV']))
        except (KeyError, ValueError, TypeError):
            continue
if not t:
    print('no data rows'); sys.exit(1)

W, H = 1400, 820
PADL, PADR, PADT, PADB = 90, 90, 80, 70
BG = (13, 17, 23)
FG = (201, 209, 217)
GRID = (48, 54, 61)
C_PV = (248, 81, 73)
C_SV = (88, 166, 255)
C_MV = (63, 185, 80)

img = Image.new('RGB', (W, H), BG)
d = ImageDraw.Draw(img)

def font(size, bold=False):
    for p in ([r'C:\Windows\Fonts\msyhbd.ttc', r'C:\Windows\Fonts\msyh.ttc'] if bold
              else [r'C:\Windows\Fonts\msyh.ttc', r'C:\Windows\Fonts\simhei.ttf']):
        try:
            return ImageFont.truetype(p, size)
        except Exception:
            continue
    return ImageFont.load_default()

f_title = font(30, True)
f_sub = font(16)
f_axis = font(16)
f_tick = font(14)
f_leg = font(17, True)

plot_w = W - PADL - PADR
plot_h = H - PADT - PADB
x0, y0 = PADL, PADT
x1, y1 = PADL + plot_w, PADT + plot_h

tmin, tmax = min(t), max(t)
if tmax <= tmin:
    tmax = tmin + 1
allt = pv + sv
tlo = min(allt)
thi = max(allt)
pad = max(5.0, (thi - tlo) * 0.12)
tlo -= pad
thi += pad
if thi <= tlo:
    thi = tlo + 10

# nice tick step
_raw = (thi - tlo) / 6.0
_step = 1
for cand in (1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500):
    if _raw <= cand:
        _step = cand
        break
else:
    _step = 500
tlo = int(tlo // _step) * _step
thi = int(-(-thi // _step)) * _step
if thi <= tlo:
    thi = tlo + _step

def X(tv):
    return x0 + (tv - tmin) / (tmax - tmin) * plot_w

def Y_T(v):
    return y1 - (v - tlo) / (thi - tlo) * plot_h

def Y_MV(v):
    return y1 - (v - 0.0) / 100.0 * plot_h

# ---- title ----
title = '炉子升温测试   %s → 100 °C @ 10 °C/min，保温 10 分钟' % (round(pv[0], 1))
d.text((PADL, 22), title, font=f_title, fill=FG)
peak = max(pv)
d.text((PADL, 58), '峰值 %.1f °C   最终 %.1f °C   采样 %d 点   时长 %.1f 分钟'
       % (peak, pv[-1], len(t), tmax / 60.0), font=f_sub, fill=(139, 148, 158))

# ---- grid + axes ----
NT = int(round((thi - tlo) / _step))
for i in range(NT + 1):
    v = tlo + _step * i
    y = Y_T(v)
    d.line([(x0, y), (x1, y)], fill=GRID, width=1)
    d.text((x0 - 12, y - 8), '%.0f' % v, font=f_tick, fill=(139, 148, 158), anchor='ra')

NM = 5
for i in range(NM + 1):
    v = 100.0 * i / NM
    y = Y_MV(v)
    d.text((x1 + 12, y - 8), '%.0f%%' % v, font=f_tick, fill=C_MV, anchor='la')

d.line([(x0, y0), (x0, y1)], fill=(90, 96, 106), width=2)
d.line([(x1, y0), (x1, y1)], fill=C_MV, width=2)
d.line([(x0, y1), (x1, y1)], fill=(90, 96, 106), width=2)

# ---- x ticks (minutes) ----
nticks = 8
for i in range(nticks + 1):
    tv = tmin + (tmax - tmin) * i / nticks
    x = X(tv)
    d.line([(x, y1), (x, y1 + 6)], fill=(90, 96, 106), width=2)
    d.text((x, y1 + 12), '%.0f' % (tv / 60.0), font=f_tick, fill=(139, 148, 158), anchor='ma')
d.text(((x0 + x1) / 2, H - 26), '时间 (分钟)', font=f_axis, fill=(139, 148, 158), anchor='ma')
d.text((22, (y0 + y1) / 2), '温度 (°C)', font=f_axis, fill=(139, 148, 158), anchor='ma')
d.text((W - 24, (y0 + y1) / 2), '输出 %', font=f_axis, fill=C_MV, anchor='ma')

# ---- MV area ----
if len(t) > 1:
    pts = [(X(t[i]), Y_MV(mv[i])) for i in range(len(t))]
    poly = pts + [(X(t[-1]), y1), (X(t[0]), y1)]
    d.polygon(poly, fill=(20, 45, 25))
    d.line(pts, fill=C_MV, width=2, joint='curve')

# ---- SV (dashed) ----
def dashed(points, colour, width=2, dash=9, gap=7):
    for i in range(len(points) - 1):
        ax, ay = points[i]
        bx, by = points[i + 1]
        dx, dy = bx - ax, by - ay
        dist = (dx * dx + dy * dy) ** 0.5
        if dist < 0.01:
            continue
        pos = 0.0
        while pos < dist:
            e = min(pos + dash, dist)
            d.line([(ax + dx * pos / dist, ay + dy * pos / dist),
                    (ax + dx * e / dist, ay + dy * e / dist)], fill=colour, width=width)
            pos = e + gap

dashed([(X(t[i]), Y_T(sv[i])) for i in range(len(t))], C_SV, 2)

# ---- PV ----
if len(t) > 1:
    d.line([(X(t[i]), Y_T(pv[i])) for i in range(len(t))], fill=C_PV, width=3, joint='curve')

# ---- target line ----
yt = Y_T(100.0)
dashed([(x0, yt), (x1, yt)], (210, 153, 34), 2, 4, 6)

# ---- legend ----
lx, ly = x1 - 430, y0 + 14
d.rectangle([lx - 14, ly - 10, lx + 420, ly + 30], fill=(22, 27, 34), outline=GRID)
d.line([(lx, ly + 10), (lx + 36, ly + 10)], fill=C_PV, width=3)
d.text((lx + 44, ly + 1), 'PV 实测温度', font=f_leg, fill=C_PV)
dashed([(lx + 170, ly + 10), (lx + 206, ly + 10)], C_SV, 3)
d.text((lx + 214, ly + 1), 'SV 设定值', font=f_leg, fill=C_SV)
d.line([(lx + 330, ly + 10), (lx + 366, ly + 10)], fill=C_MV, width=3)
d.text((lx + 374, ly + 1), 'MV %', font=f_leg, fill=C_MV)

img.save(OUT)
print('saved', OUT, img.size)
