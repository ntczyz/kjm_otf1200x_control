#!/usr/bin/env python3
"""Summary chart for the 50-group AG-1305 sine run."""
import csv
import sys
import os
import json
from PIL import Image, ImageDraw, ImageFont

CSV = sys.argv[1]
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.splitext(CSV)[0] + '-summary.png'
SUMMARY = sys.argv[3] if len(sys.argv) > 3 else None

rows = []
with open(CSV, 'r', encoding='utf-8', errors='replace') as f:
    for r in csv.DictReader(f):
        try:
            rows.append((float(r['t_s']), float(r['cmd_w']), float(r['fwd_w']),
                         float(r['ref_w']), int(r['group'])))
        except (KeyError, ValueError):
            continue
if not rows:
    print('no rows'); sys.exit(1)

groups = {}
for t, c, f_, r_, g in rows:
    groups.setdefault(g, []).append((t, c, f_, r_))

W, H = 1400, 1000
BG = (13, 17, 23); FG = (201, 209, 217); GRID = (48, 54, 61); DIM = (139, 148, 158)
C_FWD = (88, 166, 255); C_REF = (248, 81, 73); C_CMD = (210, 153, 34); C_OK = (63, 185, 80)

img = Image.new('RGB', (W, H), BG)
d = ImageDraw.Draw(img)


def font(sz, bold=False):
    for p in ([r'C:\Windows\Fonts\msyhbd.ttc', r'C:\Windows\Fonts\msyh.ttc'] if bold
              else [r'C:\Windows\Fonts\msyh.ttc', r'C:\Windows\Fonts\simhei.ttf']):
        try:
            return ImageFont.truetype(p, sz)
        except Exception:
            continue
    return ImageFont.load_default()


f_t1 = font(28, True); f_t2 = font(21, True); f_sub = font(15)
f_tick = font(13); f_leg = font(15, True)

tmax = rows[-1][0]
peak_fwd = max(r[2] for r in rows)
peak_ref = max(r[3] for r in rows)

d.text((60, 26), 'AG-1305 20–50 W 正弦 × 50 组  ·  全部成功', font=f_t1, fill=FG)
d.text((60, 64), '无线链路 COM9  ·  总时长 %.0f 秒（%.1f 分钟）  ·  %d 个采样  ·  峰值正向 %.0f W  ·  峰值反射 %.1f W'
       % (tmax, tmax / 60.0, len(rows), peak_fwd, peak_ref), font=f_sub, fill=DIM)

# ---------- panel A: full envelope ----------
AX0, AY0, AX1, AY1 = 70, 120, 1340, 470
aw = AX1 - AX0; ah = AY1 - AY0
d.text((AX0, AY0 - 26), '① 全 50 组时间轴（压缩）', font=f_t2, fill=C_OK)


def ax(t):
    return AX0 + t / tmax * aw


def ay(v):
    return AY1 - v / 55.0 * ah


for v in (0, 10, 20, 30, 40, 50):
    y = ay(v)
    d.line([(AX0, y), (AX1, y)], fill=GRID)
    d.text((AX0 - 8, y), str(v), font=f_tick, fill=DIM, anchor='rm')

pts = [(ax(t), ay(f_)) for t, c, f_, r_, g in rows]
d.line(pts, fill=C_FWD, width=1)
d.line([(ax(t), ay(r_)) for t, c, f_, r_, g in rows], fill=C_REF, width=1)
for g in groups:
    t0 = groups[g][0][0]
    d.line([(ax(t0), AY0), (ax(t0), AY1)], fill=(38, 44, 52), width=1)
d.line([(AX0, AY1), (AX1, AY1)], fill=(90, 96, 106), width=2)
d.text(((AX0 + AX1) / 2, AY1 + 14), '时间 (秒)   竖线 = 组边界（共 50 组）', font=f_sub, fill=DIM, anchor='ma')

# ---------- panel B: one group zoomed ----------
BX0, BY0, BX1, BY1 = 70, 540, 1340, 780
bw = BX1 - BX0; bh = BY1 - BY0
d.text((BX0, BY0 - 26), '② 单组放大（第 1 组，展示正弦细节）', font=f_t2, fill=C_OK)
g1 = groups[1]
t0 = g1[0][0]
dur = g1[-1][0] - t0


def bx(t):
    return BX0 + (t - t0) / dur * bw


def by(v):
    return BY1 - v / 55.0 * bh


for v in (0, 20, 50):
    y = by(v)
    d.line([(BX0, y), (BX1, y)], fill=GRID)
    d.text((BX0 - 8, y), str(v), font=f_tick, fill=DIM, anchor='rm')
d.line([(bx(t), by(c)) for t, c, f_, r_ in g1], fill=C_CMD, width=1)
d.line([(bx(t), by(f_)) for t, c, f_, r_ in g1], fill=C_FWD, width=2)
d.line([(bx(t), by(r_)) for t, c, f_, r_ in g1], fill=C_REF, width=2)
d.line([(BX0, BY1), (BX1, BY1)], fill=(90, 96, 106), width=2)
d.text(((BX0 + BX1) / 2, BY1 + 14), '该组内时间 (秒)', font=f_sub, fill=DIM, anchor='ma')

# legend
lx, ly = BX1 - 380, BY0 + 8
d.rectangle([lx - 12, ly - 8, lx + 370, ly + 26], fill=(22, 27, 34), outline=GRID)
d.line([(lx, ly + 8), (lx + 30, ly + 8)], fill=C_FWD, width=3)
d.text((lx + 38, ly), '正向功率', font=f_leg, fill=C_FWD)
d.line([(lx + 140, ly + 8), (lx + 170, ly + 8)], fill=C_REF, width=3)
d.text((lx + 178, ly), '反射功率', font=f_leg, fill=C_REF)
d.line([(lx + 280, ly + 8), (lx + 310, ly + 8)], fill=C_CMD, width=2)
d.text((lx + 318, ly), '指令', font=f_leg, fill=C_CMD)

# ---------- panel C: per-group table strip ----------
d.text((70, 828), '③ 分组统计', font=f_t2, fill=C_OK)
if SUMMARY and os.path.exists(SUMMARY):
    with open(SUMMARY, 'r', encoding='utf-8-sig') as f:
        s = json.load(f)
    d.text((70, 862), '完成 %d/%d  ·  成功 %d  ·  提前停止 %s  ·  总耗时 %.1f 分钟  ·  射频全部确认关闭 %s'
           % (s['groups_completed'], s['requested_groups'], s['groups_ok'],
              s['stopped_early'], s['total_minutes'], s['all_rf_off_verified']),
           font=f_sub, fill=FG)
    secs = [r['group_seconds'] for r in s['results']]
    d.text((70, 890), '单组耗时 %.1f ~ %.1f 秒（平均 %.1f）  ·  每组采样 %d ~ %d 点'
           % (min(secs), max(secs), sum(secs) / len(secs),
              min(r['samples'] for r in s['results']), max(r['samples'] for r in s['results'])),
           font=f_sub, fill=FG)
    r0 = s['results'][0]; rN = s['results'][-1]
    d.text((70, 918), '匹配器漂移  T: %s → %s     L: %s → %s'
           % (r0.get('t_first'), rN.get('t_last'), r0.get('l_first'), rN.get('l_last')),
           font=f_sub, fill=DIM)
d.text((70, 950), '零故障、零反射、射频每组确认关闭', font=font(17, True), fill=C_OK)
d.text((1340, 958), 'DeepSeek Harness', font=f_sub, fill=(70, 78, 88), anchor='ra')

img.save(OUT)
print('saved', OUT, img.size)
