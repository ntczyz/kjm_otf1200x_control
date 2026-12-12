#!/usr/bin/env python3
"""
Live dashboard + LINK-LOSS DETECTION for the furnace heating test.

Endpoints
    /live.html   the dashboard
    /data.csv    converted CSV: elapsed_s,PV_C,SV_C,MV_pct,phase
    /status.json {"age_s":…,"rows":…,"link_ok":…,"last":…,"msg":…}

Link detection
    The heating script writes the CSV every ~3 s. If the newest CSV has not
    changed for more than STALE_S seconds we report link_ok=false, which the
    page shows as a red banner.
"""
import http.server
import socketserver
import os
import glob
import sys
import json
import time

PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8766
ROOT = sys.argv[1] if len(sys.argv) > 1 else r'C:\Users\endmin\Documents\Deepseek\scripts'
HTML_DIR = os.path.join(ROOT, 'heat-live')
STALE_S = 12.0          # CSV should refresh every ~3 s; 12 s means something is wrong


def latest_csv():
    files = glob.glob(os.path.join(ROOT, 'heat-test-*.csv'))
    if not files:
        return None
    return max(files, key=os.path.getmtime)


def read_rows():
    """Return (rows, last_time_str, mtime) where rows are converted CSV lines."""
    p = latest_csv()
    if not p:
        return None, None, None
    try:
        mtime = os.path.getmtime(p)
    except OSError:
        return None, None, None
    rows = ['elapsed_s,PV_C,SV_C,MV_pct,phase']
    last_time = ''
    try:
        with open(p, 'r', encoding='utf-8', errors='replace') as f:
            f.readline()  # header
            for line in f:
                line = line.strip()
                if not line:
                    continue
                parts = line.split(',')
                if len(parts) < 8:
                    continue
                t, pv, sv, mv = parts[1], parts[3], parts[5], parts[6]
                try:
                    phase = 'hold' if float(sv) >= 99.0 else 'ramp'
                except Exception:
                    phase = 'ramp'
                rows.append('%s,%s,%s,%s,%s' % (t, pv, sv, mv, phase))
                last_time = parts[0]
    except Exception:
        return None, None, None
    return rows, last_time, mtime


def status_obj():
    rows, last_time, mtime = read_rows()
    if mtime is None:
        return {
            'link_ok': False,
            'age_s': None,
            'rows': 0,
            'last': '',
            'msg': '尚未找到加热测试 CSV'
        }
    age = time.time() - mtime
    ok = age <= STALE_S
    msg = '连接正常' if ok else ('数据已停更 %.0f 秒 —— 可能掉线' % age)
    return {
        'link_ok': ok,
        'age_s': round(age, 1),
        'rows': max(0, len(rows) - 1),
        'last': last_time,
        'msg': msg,
        'stale_limit_s': STALE_S
    }


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=HTML_DIR, **k)

    def do_GET(self):
        if self.path.startswith('/status.json'):
            body = json.dumps(status_obj()).encode('utf-8')
            self.send_response(200)
            self.send_header('Content-Type', 'application/json; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if self.path.startswith('/data.csv'):
            rows, _last, mtime = read_rows()
            if rows is None:
                self.send_error(404, 'no heating csv yet')
                return
            body = '\r\n'.join(rows).encode('utf-8')
            self.send_response(200)
            self.send_header('Content-Type', 'text/csv; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if self.path == '/' or self.path == '':
            self.path = '/live.html'
        super().do_GET()

    def log_message(self, *a):
        pass


socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(('127.0.0.1', PORT), Handler) as httpd:
    print('serving %s on http://127.0.0.1:%d/live.html' % (HTML_DIR, PORT), flush=True)
    print('csv: %s' % (latest_csv() or '(none yet)'), flush=True)
    print('stale limit: %.0f s' % STALE_S, flush=True)
    httpd.serve_forever()
