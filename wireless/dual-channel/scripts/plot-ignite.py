#!/usr/bin/env python3
"""Plot the AG-1305 ignition + sine run."""
import csv
import sys
import os
from PIL import Image, ImageDraw, ImageFont

CSV = sys.argv[1] if len(sys.argv) > 1 else None
if not CSV or not os.path.exists(CSV):
    print('csv not found'); sys.exit(1)
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.splitext(CSV)[0] + '.png'

t, fwd, ref, cmd, T, L = [], [], [], [], [], []
with open(CSV, 'r', encoding='utf-8', errors='replace') as f:
    r = csv.DictReader(f)
    for row in r:
        try:
            t.append(float(row['t_s']))
            fwd.append(float(row['fwd_w']))
            ref.append(float(row['ref_w']))
            cmd.append(float(row['cmd_w']))
            T.append(float(row['T_pct']))
            L.append(float(row['L_pct']))
        except (KeyError, ValueError, TypeError):
            continue
if not t:
    print('no rows'); sys.exit(1)

W, H = 1400, 860
PADL, PADR, PADT, PADB = 90, 90, 86, 70
BG = (13, 17, 23); FG = (201, 209, 217); GRID = (48, 54, 61); DIM = (139, 148, 158)
C_FWD = (88, 166, 255); C_REF = (248, 81, 73); C_CMD = (210, 153, 34)

img = Image.new('RGB', (W, H), BG)
d = ImageDraw.Draw(img)

def font(sz, bold=False):
    ps = ([r'C:\Windows\Fonts\msyhbd.ttc', r'C:\Windows\Fonts\msyh.ttc'] if bold
          else [r'C:\Windows\Fonts\msyh.ttc', r'C:\Windows\Fonts\simhei.ttf'])
    for p in ps:
        try: return ImageFont.truetype(p, sz)
        except Exception: continue
    return ImageFont.load_default()

f_title = font(30, True); f_sub = font(16); f_axis = font(16)
f_tick = font(14); f_leg = font(16, True)

plot_w = W - PADL - PADR
plot_h = H - PADT - PADB
x0, y0 = PADL, PADT
x1, y1 = PADL + plot_w, PADT + plot_h

tmin, tmax = min(t), max(t)
if tmax <= tmin: tmax = tmin + 1
ymax = max(max(fwd), max(ref), max(cmd)) * 1.15
if ymax <= 0: ymax = 60

def X(v): return x0 + (v - tmin) / (tmax - tmin) * plot_w
def Y(v): return y1 - (v / ymax) * plot_h

d.text((PADL, 24), 'AG-1305 起辉 + 20–50 W 正弦循环', font=f_title, fill=FG)
d.text((PADL, 62), '无线链路 COM9 · 峰值正向 %.0f W · 峰值反射 %.1f W · 采样 %d 点 · %.0f 秒'
       % (max(fwd), max(ref), len(t), tmax), font=f_sub, fill=DIM)

# grid
step = 10
v = 0
while v <= ymax:
    y = Y(v)
    d.line([(x0, y), (x1, y)], fill=GRID, width=1)
    d.text((x0 - 12, y - 8), '%d' % v, font=f_tick, fill=DIM, anchor='ra')
    v += step
nt = 8
for i in range(nt + 1):
    tv = tmin + (tmax - tmin) * i / nt
    x = X(tv)
    d.line([(x, y1), (x, y1 + 6)], fill=(90, 96, 106), width=2)
    d.text((x, y1 + 12), '%.0f' % tv, font=f_tick, fill=DIM, anchor='ma')

d.line([(x0, y0), (x0, y1)], fill=(90, 96, 106), width=2)
d.line([(x0, y1), (x1, y1)], fill=(90, 96, 106), width=2)
d.text(((x0 + x1) / 2, H - 26), '时间 (秒)', font=f_axis, fill=DIM, anchor='ma')
d.text((22, (y0 + y1) / 2), '功率 (W)', font=f_axis, fill=DIM, anchor='ma')

# command (thin)
if len(t) > 1:
    d.line([(X(t[i]), Y(cmd[i])) for i in range(len(t))], fill=C_CMD, width=1)
    d.line([(X(t[i]), Y(fwd[i])) for i in range(len(t))], fill=C_FWD, width=3, joint='curve')
    d.line([(X(t[i]), Y(ref[i])) for i in range(len(t))], fill=C_REF, width=2, joint='curve')

# ignition marker: first sample with ref > 5
ig = None
for i in range(len(t)):
    if ref[i] > 5:
        ig = t[i]; break
if ig is not None:
    xi = X(ig)
    for yy in range(y0 + 8, y1, 14):
        d.line([(xi, yy), (xi, min(yy + 7, y1))], fill=(63, 185, 80), width=2)
    d.text((xi + 8, y0 + 10), '⚡ 起辉 %.1f s' % ig, font=f_leg, fill=(63, 185, 80))

# legend
lx, ly = x1 - 400, y0 + 12
d.rectangle([lx - 14, ly - 10, lx + 390, ly + 34], fill=(22, 27, 34), outline=GRID)
d.line([(lx, ly + 10), (lx + 34, ly + 10)], fill=C_FWD, width=3)
d.text((lx + 42, ly + 1), '正向功率', font=f_leg, fill=C_FWD)
d.line([(lx + 152, ly + 10), (lx + 186, ly + 10)], fill=C_REF, width=3)
d.text((lx + 194, ly + 1), '反射功率', font=f_leg, fill=C_REF)
d.line([(lx + 300, ly + 10), (lx + 334, ly + 10)], fill=C_CMD, width=2)
d.text((lx + 342, ly + 1), '指令', font=f_leg, fill=C_CMD)

img.save(OUT)
print('saved', OUT, img.size)
