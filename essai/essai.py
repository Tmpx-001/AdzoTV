"""Lance l'appli sur un emulateur face a un faux serveur Xtream et prend des captures."""
import json, os, re, struct, subprocess, threading, time, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

def png(n):
    c = bytes([(n*67) % 200 + 30, (n*131) % 200 + 30, (n*29) % 200 + 30])
    raw = (b'\0' + c*40) * 60
    k = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t+d))
    return b'\x89PNG\r\n\x1a\n' + k(b'IHDR', struct.pack('>IIBBBBB', 40, 60, 8, 2, 0, 0, 0)) + k(b'IDAT', zlib.compress(raw)) + k(b'IEND', b'')

H = 'http://10.0.2.2:8080'
VC = {'1': 'FR| ACTION', '2': 'FR| NETFLIX FILMS', '3': 'FR| DISNEY+', '4': 'FR| DESSINS ANIMES', '5': 'EN| NETFLIX MOVIES'}
SC = {'11': 'FR| SERIES NETFLIX', '12': 'FR| SERIES APPLE TV+', '13': 'FR| MANGA VOSTFR'}
VOD = [('Film action %d' % i, '1') for i in range(12)] + [('Spider-Man : test', '1'), ('Iron Man (2008)', '1'), ('The Batman', '1')] \
    + [('Film Netflix %d' % i, '2') for i in range(9)] + [('Thor : Ragnarok', '3'), ('Conte %d' % 1, '3'), ('Dessin 1', '4'), ('Movie 1', '5')]
SER = [('Serie Netflix %d' % i, '11') for i in range(8)] + [('Loki', '12'), ('The Mandalorian', '12'), ('Manga 1', '13')]
vod = [dict(stream_id=100+i, name=n, category_id=c, container_extension='mp4', stream_icon=H+'/img/%d' % i, rating=None) for i, (n, c) in enumerate(VOD)]
ser = [dict(series_id=str(500+i), name=n, category_id=c, cover=H+'/img/%d' % (i+40), backdrop_path=[]) for i, (n, c) in enumerate(SER)]
M3U = '#EXTM3U\n' + ''.join('#EXTINF:-1 group-title="%s",%s\n%s/live/u/p/%d.ts\n' % (g, n, H, i) for i, (g, n) in enumerate(
    [('FR| GENERALISTE', 'Chaine %d' % i) for i in range(6)] + [('FR| SPORT', 'Sport %d' % i) for i in range(4)] + [('UK| NEWS', 'News 1')]))

class S(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        cats = lambda d: [dict(category_id=k, category_name=v) for k, v in d.items()]
        sel = lambda l: [x for x in l if q.get('category_id') in (None, x['category_id'])]
        code, body = 200, b''
        if u.path == '/get.php': body = M3U.encode()
        elif u.path.startswith('/img/'): body = png(int(u.path[5:]))
        elif u.path == '/player_api.php':
            body = json.dumps({'get_vod_categories': lambda: cats(VC), 'get_series_categories': lambda: cats(SC),
                'get_vod_streams': lambda: sel(vod), 'get_series': lambda: sel(ser),
                'get_series_info': lambda: {'episodes': {'1': [dict(id=str(n), season=1, episode_num=n, title='Episode', container_extension='mp4') for n in (1, 2, 3)]}},
            }[q['action']]()).encode()
        else: code = 404
        self.send_response(code); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

threading.Thread(target=ThreadingHTTPServer(('0.0.0.0', 8080), S).serve_forever, daemon=True).start()
def adb(*a, **k): return subprocess.run(['adb', *a], capture_output=True, **k).stdout
os.makedirs('captures', exist_ok=True)
def shot(n): open('captures/%s.png' % n, 'wb').write(adb('exec-out', 'screencap', '-p'))
def dump():
    adb('shell', 'uiautomator', 'dump', '/sdcard/u.xml'); return adb('exec-out', 'cat', '/sdcard/u.xml').decode('utf8', 'replace')
def tap(text):
    for _ in range(15):
        m = re.search(r'text="[^"]*%s[^"]*"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"' % re.escape(text), dump())
        if m:
            a, b, c, d = map(int, m.groups()); adb('shell', 'input', 'tap', str((a+c)//2), str((b+d)//2)); time.sleep(3); return
        time.sleep(1)
    shot('echec'); print(dump()); raise SystemExit('introuvable : ' + text)
def expect(*texts, absent=()):
    d = dump()
    for t in texts:
        if t not in d: shot('echec'); print(d); raise SystemExit('attendu : ' + t)
    for t in absent:
        if t in d: shot('echec'); print(d); raise SystemExit('en trop : ' + t)
    print('OK', texts)

print(adb('install', '-r', 'src/AdzoTV/app/build/outputs/apk/debug/app-debug.apk'))
adb('shell', 'wm', 'size', '1080x1920'); adb('shell', 'wm', 'density', '320')
xml = '<?xml version="1.0" encoding="utf-8"?><map><string name="url">%s/get.php?username=u&amp;password=p&amp;type=m3u_plus</string></map>' % H
adb('shell', 'run-as com.adzo.tv sh -c "mkdir -p shared_prefs; cat > shared_prefs/adzo_tv.xml"', input=xml.encode())
print(adb('shell', 'run-as com.adzo.tv cat shared_prefs/adzo_tv.xml'))
adb('shell', 'am', 'start', '-n', 'com.adzo.tv/.MainActivity'); time.sleep(12)
try:
    expect('Chaine 0', 'Sport', 'Infos', 'Live'); shot('1-live')
    tap('text="Sport"'[6:-1]); 
    expect('FR| SPORT', absent=('Chaine 0',)); shot('2-live-sport')
    tap('Films'); expect('Film action 0', 'Netflix', 'Marvel'); shot('3-films')
    tap('text="Netflix"'[6:-1]); expect('Film Netflix 0', 'EN| NETFLIX MOVIES', absent=('FR| ACTION',)); shot('4-films-netflix')
    tap('Marvel'); expect('Spider-Man', 'Iron Man', 'Thor', absent=('The Batman', 'Film Netflix')); shot('5-films-marvel')
    tap('Séries'); expect('Serie Netflix 0'); shot('6-series')
    tap('Marvel'); expect('Loki', absent=('Mandalorian',)); shot('7-series-marvel')
    tap('text="Loki"'[6:-1]); expect('S01E01', 'S01E03'); shot('8-episodes')
    adb('shell', 'input', 'keyevent', 'BACK'); time.sleep(2); expect('Loki', absent=('S01E01',))
    # telecommande : descendre des univers vers la liste puis a droite vers les affiches
    for k in ('DPAD_UP',)*4 + ('DPAD_DOWN',)*3 + ('DPAD_RIGHT',): adb('shell', 'input', 'keyevent', k); time.sleep(.5)
    time.sleep(2); shot('9-telecommande')
    print([m for m in re.findall(r'<node [^>]*focused="true"[^>]*>', dump())])
    tap('Live'); expect('Chaine 0'); print('TOUT EST BON')
finally:
    print(adb('logcat', '-d', '-s', 'AndroidRuntime:E').decode('utf8', 'replace')[-4000:])
