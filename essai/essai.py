"""Lance l'appli sur une tele virtuelle face au faux serveur et prend des captures."""
import os, re, subprocess, threading, time
from serveur import H, serve
threading.Thread(target=serve, daemon=True).start()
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
xml = '<?xml version="1.0" encoding="utf-8"?><map><string name="url">%s/get.php?username=u&amp;password=p&amp;type=m3u_plus</string></map>' % H
adb('shell', 'run-as com.adzo.tv sh -c "mkdir -p shared_prefs; cat > shared_prefs/adzo_tv.xml"', input=xml.encode())
print(adb('shell', 'run-as com.adzo.tv cat shared_prefs/adzo_tv.xml'))
adb('shell', 'am', 'start', '-n', 'com.adzo.tv/.MainActivity'); time.sleep(12)
try:
    expect('Chaine 0', 'Sport', 'Infos', 'Live'); shot('1-live')
    tap('text="Sport"'[6:-1]); 
    expect('FR| SPORT', absent=('Chaine 0',)); shot('2-live-sport')
    tap('Films'); expect('Film action 0', 'Netflix', 'Marvel', 'Rechercher'); shot('3-films')
    tap('text="Netflix"'[6:-1]); expect('Film Netflix 0', 'EN| NETFLIX MOVIES', absent=('FR| ACTION',)); shot('4-films-netflix')
    tap('Marvel'); expect('Spider-Man', 'Iron Man', 'Thor', absent=('The Batman', 'Film Netflix')); shot('5-films-marvel')
    tap('Séries'); expect('Serie Netflix 0'); shot('6-series')
    tap('Marvel'); expect('Loki', absent=('Mandalorian',)); shot('7-series-marvel')
    tap('text="Loki"'[6:-1]); expect('S01E01', 'S01E03'); shot('8-episodes')
    adb('shell', 'input', 'keyevent', 'BACK'); time.sleep(2); expect('Loki', absent=('S01E01',))
    # telecommande seule, touche par touche
    def key(k):
        adb('shell', 'input', 'keyevent', k); time.sleep(1.5)
        d = dump(); m = re.search(r'<node [^>]*focused="true"[^>]*>', d)
        print('TOUCHE', k, re.search(r'class="[^"]*" .*?bounds="[^"]*"', m[0])[0][:20] + re.search(r'bounds="[^"]*"', m[0])[0] if m else 'aucun', flush=True)
    for k in ['DPAD_UP'] * 4 + ['DPAD_DOWN'] * 4 + ['DPAD_RIGHT'] * 2 + ['DPAD_LEFT'] * 3 + ['DPAD_UP', 'DPAD_RIGHT', 'DPAD_CENTER', 'DPAD_DOWN', 'DPAD_RIGHT']: key(k)
    shot('9-telecommande')
    tap('Live'); expect('Chaine 0'); print('TOUT EST BON')
finally:
    print(adb('logcat', '-d', '-s', 'AndroidRuntime:E').decode('utf8', 'replace')[-4000:])
