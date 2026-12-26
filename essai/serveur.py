"""Faux serveur Xtream + fausse tele DLNA. Usage : serveur.py [adresse annoncee]"""
import json, os, re, socket, ssl, struct, subprocess, tempfile, urllib.request, threading, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

def png(n):
    c = bytes([(n*67) % 200 + 30, (n*131) % 200 + 30, (n*29) % 200 + 30])
    raw = (b'\0' + c*40) * 60
    k = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t+d))
    return b'\x89PNG\r\n\x1a\n' + k(b'IHDR', struct.pack('>IIBBBBB', 40, 60, 8, 2, 0, 0, 0)) + k(b'IDAT', zlib.compress(raw)) + k(b'IEND', b'')

import sys
H = 'http://%s:8080' % (sys.argv[1] if len(sys.argv) > 1 else '10.0.2.2')
VC = {'1': 'FR| ACTION', '2': 'FR| NETFLIX FILMS', '3': 'FR| DISNEY+', '4': 'FR| DESSINS ANIMES', '5': 'EN| NETFLIX MOVIES'}
SC = {'11': 'FR| SERIES NETFLIX', '12': 'FR| SERIES APPLE TV+', '13': 'FR| MANGA VOSTFR'}
VOD = [('Film action %d' % i, '1') for i in range(12)] + [('Spider-Man : test', '1'), ('Iron Man (2008)', '1'), ('The Batman', '1')] \
    + [('Film Netflix %d' % i, '2') for i in range(9)] + [('Thor : Ragnarok', '3'), ('Conte %d' % 1, '3'), ('Dessin 1', '4'), ('Movie 1', '5')]
SER = [('Serie Netflix %d' % i, '11') for i in range(8)] + [('Loki', '12'), ('The Mandalorian', '12'), ('Manga 1', '13')]
vod_ext = lambda n: 'mkv' if n == 'Iron Man (2008)' else 'mp4'
vod = [dict(stream_id=100+i, name=n, category_id=c, container_extension=vod_ext(n), stream_icon=H+'/img/%d' % i, rating=None) for i, (n, c) in enumerate(VOD)]
ser = [dict(series_id=str(500+i), name=n, category_id=c, cover=H+'/img/%d' % (i+40), backdrop_path=[]) for i, (n, c) in enumerate(SER)]
M3U = '#EXTM3U\n' + ''.join('#EXTINF:-1 group-title="%s",%s\n%s/live/u/p/%d.ts\n' % (g, n, H, i) for i, (g, n) in enumerate(
    [('FR| GENERALISTE', 'Chaine %d' % i) for i in range(6)] + [('FR| SPORT', 'Sport %d' % i) for i in range(4)] + [('UK| NEWS', 'News 1')]))

LC = {'21': 'FR| GENERALISTE', '22': 'FR| SPORT', '23': 'UK| NEWS'}
LIVE = [('Chaine %d' % i, '21') for i in range(6)] + [('Sport %d' % i, '22') for i in range(4)] + [('News 1', '23')]
live = [dict(stream_id=i, name=n, category_id=c, stream_icon='') for i, (n, c) in enumerate(LIVE)]
HLS = '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:21\n#EXTINF:20,\n/seg.ts\n#EXT-X-ENDLIST\n'
TV = '''<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device><friendlyName>Tele du salon</friendlyName><serviceList>
<service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType><controlURL>/rc</controlURL></service>
<service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/avt</controlURL></service></serviceList></device></root>'''
soap = []
def ssdp():
    k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); k.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    k.bind(('0.0.0.0', 1900))
    while True:
        d, a = k.recvfrom(2048)
        if b'M-SEARCH' in d: k.sendto(('HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:service:AVTransport:1\r\nLOCATION: http://%s:8080/tv.xml\r\n\r\n' % (sys.argv[1] if len(sys.argv) > 1 else '127.0.0.1')).encode(), a)

class S(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        b = self.rfile.read(int(self.headers['Content-Length'])).decode()
        a = self.headers['SOAPACTION']; r = b''
        if 'GetTransportInfo' in a:   # refuse l'adresse directe, lit celle relayee par l'iPhone
            on = '/v.' in [x for x in soap if 'SetAVTransportURI' in x][-1]
            r = ('<CurrentTransportState>%s</CurrentTransportState>' % ('PLAYING' if on else 'STOPPED')).encode()
        else: soap.append(a + b)
        self.send_response(200); self.send_header('Content-Length', str(len(r))); self.end_headers(); self.wfile.write(r)
    def do_HEAD(self): self.do_GET()
    def do_GET(self):
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        cats = lambda d: [dict(category_id=k, category_name=v) for k, v in d.items()]
        sel = lambda l: [x for x in l if q.get('category_id') in (None, x['category_id'])]
        code, body = 200, b''
        if u.path == '/get.php': body = M3U.encode()
        elif u.path.startswith('/img/'): body = png(int(u.path[5:]))
        elif u.path == '/tv.xml': body = TV.encode()
        elif u.path == '/soap': body = json.dumps(soap).encode()
        elif u.path == '/cast': body = json.dumps(cast).encode()
        elif u.path.endswith('.m3u8'): body = HLS.encode()
        elif u.path[-4:] in ('.mp4', '.mkv') or u.path.endswith('.ts'):
            body = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'v.' + u.path.rsplit('.', 1)[1]), 'rb').read()
        elif u.path == '/player_api.php':
            body = json.dumps({'get_live_categories': lambda: cats(LC), 'get_live_streams': lambda: sel(live), 'get_vod_categories': lambda: cats(VC), 'get_series_categories': lambda: cats(SC),
                'get_vod_streams': lambda: sel(vod), 'get_series': lambda: sel(ser),
                'get_vod_info': lambda: {'info': dict(plot='Resume du film. ' * 12, genre='Action', releasedate='2008-04-30', duration='02:06:00', rating='7.9', cast='Actrice Une, Acteur Deux', director='Realisatrice')},
                'get_series_info': lambda: {'info': dict(plot='Resume de la serie.', genre='Fantastique', releaseDate='2021-06-09', rating=8, cast=None), 'episodes': {'1': [dict(id=str(n), season=1, episode_num=n, title='Episode', container_extension='mp4') for n in (1, 2, 3)]}},
            }[q['action']]()).encode()
        else: code = 404
        rg = re.match(r'bytes=(\d+)-(\d*)', self.headers.get('Range') or '')
        total = len(body)
        if rg and code == 200:
            a = int(rg[1]); z = min(int(rg[2] or total - 1), total - 1); body = body[a:z+1]; code = 206
        self.send_response(code)
        if code == 206: self.send_header('Content-Range', 'bytes %d-%d/%d' % (a, z, total))
        self.send_header('Accept-Ranges', 'bytes')
        if u.path.endswith('.mp4'): self.send_header('Content-Type', 'video/mp4')
        if u.path.endswith('.m3u8'): self.send_header('Content-Type', 'application/vnd.apple.mpegurl')
        self.send_header('Content-Length', str(len(body))); self.end_headers()
        if self.command != 'HEAD': self.wfile.write(body)

cast = []
def pb(src, dst, ns, js):
    def t(n, x):
        x = x.encode(); l = len(x); v = b''
        while l > 127: v += bytes([l & 127 | 128]); l >>= 7
        return bytes([n << 3 | 2]) + v + bytes([l]) + x
    m = b'\x08\0' + t(2, src) + t(3, dst) + t(4, ns) + b'\x28\0' + t(6, json.dumps(js)); return struct.pack('>I', len(m)) + m
def unpb(b):
    i, o = 0, {}
    while i < len(b):
        k = b[i]; i += 1; n = s = 0
        while True:
            c = b[i]; i += 1; n |= (c & 127) << s; s += 7
            if c < 128: break
        if k & 7 == 2: o[k >> 3] = b[i:i+n].decode(); i += n
    return o
running = refused = False; pstate = None; cuts = set()
def chromecast(c):
    global running, refused, pstate
    """Refuse la premiere tentative d'un MKV, lit vraiment ce qu'on lui envoie sinon."""
    NS = 'urn:x-cast:com.google.cast.'
    f = c.makefile('rb')
    st = lambda state: {'type': 'MEDIA_STATUS', 'status': [{'mediaSessionId': 7, 'playerState': state, 'currentTime': 42.0}]}
    while True:
        h = f.read(4)
        if len(h) < 4: return
        m = unpb(f.read(struct.unpack('>I', h)[0])); j = json.loads(m[6]); t = j['type']; rid = j.get('requestId', 0)
        say = lambda ns, js: c.sendall(pb(m[3], m[2], NS + ns, dict(js, requestId=rid)))
        if t == 'PING': say('tp.heartbeat', {'type': 'PONG'}); continue
        # Coupures volontaires : une a l'ouverture, une pendant la lecture
        if t == 'LAUNCH' and 'LAUNCH' not in cuts: cuts.add('LAUNCH'); cast.append(dict(type='COUPURE')); c.close(); f.close(); return
        if t == 'LAUNCH': running = True
        if t == 'STOP': running = False; pstate = None
        if t == 'GET_STATUS' and m[4].endswith('receiver'):
            cast.append(dict(type='REPRISE')); say('receiver', {'type': 'RECEIVER_STATUS', 'status': {'applications': [{'appId': 'CC1AD845', 'transportId': 'web-1', 'sessionId': 'ses-1'}] if running else []}}); continue
        if t == 'GET_STATUS': say('media', st(pstate) if pstate else {'type': 'MEDIA_STATUS', 'status': []}); continue
        if t == 'LAUNCH': say('receiver', {'type': 'RECEIVER_STATUS', 'status': {'applications': [{'appId': j['appId'], 'transportId': 'web-1', 'sessionId': 'ses-1'}]}})
        elif t == 'LOAD':
            u = j['media']['contentId']; e = dict(url=u, mime=j['media']['contentType'])
            if '.mkv' in u and not refused: refused = True; cast.append(dict(e, type='REFUS')); say('media', {'type': 'LOAD_FAILED'}); continue
            r = urllib.request.urlopen(u); d = r.read(); e['cors'] = r.headers.get('Access-Control-Allow-Origin')
            if d.startswith(b'#EXTM3U'):
                seg = [l for l in d.decode().split() if not l.startswith('#')][0]
                r = urllib.request.urlopen(urllib.request.Request(seg, headers={'Range': 'bytes=0-999'})); e.update(seg=seg, segstatus=r.status, segtype=r.headers['Content-Type'], n=len(r.read()))
            else: e['n'] = len(d)
            cast.append(dict(e, type='LOAD')); pstate = 'PLAYING'; say('media', st('PLAYING')); continue
        elif t in ('PLAY', 'PAUSE', 'SEEK'): pstate = 'PAUSED' if t == 'PAUSE' else 'PLAYING'; say('media', st(pstate))
        cast.append(dict(type=t, t=j.get('currentTime')))
        if t == 'SEEK' and 'SEEK' not in cuts: cuts.add('SEEK'); cast.append(dict(type='COUPURE')); c.close(); f.close(); return
def castserver():
    d = tempfile.mkdtemp(); k = d + '/k.pem'
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', k, '-out', d + '/c.pem', '-days', '2', '-subj', '/CN=cast'], check=True, capture_output=True)
    x = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); x.load_cert_chain(d + '/c.pem', k)
    s = socket.create_server(('0.0.0.0', 8009))
    try: subprocess.Popen(['dns-sd', '-R', 'pop-essai', '_googlecast._tcp', 'local', '8009', 'fn=Freebox Player Pop'], stdout=subprocess.DEVNULL)
    except FileNotFoundError: pass
    while True:
        try: c = x.wrap_socket(s.accept()[0], server_side=True)
        except (OSError, ssl.SSLError) as e: print('cast', e, flush=True); continue
        threading.Thread(target=chromecast, args=(c,), daemon=True).start()

def serve():
    ThreadingHTTPServer(('0.0.0.0', 8080), S).serve_forever()

if __name__ == '__main__':
    threading.Thread(target=ssdp, daemon=True).start()
    threading.Thread(target=castserver, daemon=True).start()
    serve()
