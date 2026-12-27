"""Màn POS giả: vẽ, nhận thao tác qua stdin (JSON từng dòng), phát H.264 ra stdout: [độ dài 4][cờ][pts 8][Annex B]."""
import io, sys, json, time, struct, threading, queue
from fractions import Fraction
import av
from PIL import Image, ImageDraw, ImageFont

SW, SH = 1920, 1080
F = lambda n: ImageFont.truetype(r'C:\Windows\Fonts\segoeui.ttf', n)
f1, f2, f3 = F(34), F(26), F(44)
inbox = queue.Queue()
S = dict(w=1280, h=720, fps=30, key=True, bit=4_000_000, scroll=0.0, v=0.0, text='', taps=[], field=False, log='', guide=[], msg='', land=True)

def reader():
    for line in sys.stdin:
        inbox.put(json.loads(line))
    inbox.put(None)
threading.Thread(target=reader, daemon=True).start()

names = ['Cà phê sữa đá', 'Bạc xỉu', 'Trà đào cam sả', 'Trà sữa trân châu', 'Sinh tố bơ', 'Nước ép cam', 'Bánh mì thịt', 'Mì xào bò', 'Cơm tấm sườn', 'Phở tái']

def draw():
    land = S['land']; W, H = (SW, SH) if land else (SH, SW)
    im = Image.new('RGB', (W, H), '#ffffff'); d = ImageDraw.Draw(im)
    for i in range(60):
        y = 150 + i * 90 - S['scroll']
        if y < 60 or y > H - 60: continue
        d.rectangle((40, y, W * .62, y + 80), fill='#f1f5f7'); d.text((60, y + 18), f'{i+1}. {names[i % 10]}', font=f1, fill='#17202a'); d.text((W * .5, y + 20), f'{20 + i}.000 đ', font=f2, fill='#147a7c')
    d.rectangle((0, 0, W, 140), fill='#28bdbf'); d.text((40, 70), 'SBOX POS · bán hàng', font=f3, fill='white')
    d.rectangle((0, 0, W, 48), fill='#0b3d3e'); d.text((20, 6), time.strftime('%H:%M:%S'), font=f2, fill='white')
    d.rectangle((W * .66, 180, W - 40, 270), outline='#147a7c' if S['field'] else '#c5ced6', width=5); d.text((W * .66 + 16, 200), S['text'] or 'Tìm món', font=f1, fill='#17202a' if S['text'] else '#9aa6b0')
    d.rounded_rectangle((W * .66, H - 260, W - 40, H - 140), 18, fill='#147a7c'); d.text((W * .74, H - 226), 'Thanh toán', font=f3, fill='white')
    d.text((W * .66, 300), S['log'][:48], font=f2, fill='#c62f27')
    d.rectangle((0, H - 72, W, H), fill='#000000'); d.text((W * .3, H - 60), '<      O      []', font=f1, fill='white')
    now = time.time()
    for g in S['guide']: 
        if len(g[1]) > 1: d.line([(x * W, y * H) for x, y in g[1]], fill=g[0], width=8)
        else: x, y = g[1][0]; d.ellipse((x * W - 40, y * H - 40, x * W + 40, y * H + 40), outline=g[0], width=8)
    S['taps'] = [t for t in S['taps'] if now - t[2] < 1.5]
    for x, y, _ in S['taps']: d.line((x * W - 30, y * H, x * W + 30, y * H), fill='red', width=6); d.line((x * W, y * H - 30, x * W, y * H + 30), fill='red', width=6)
    if S['msg']: d.rectangle((W * .2, H * .4, W * .8, H * .55), fill='#17202a'); d.text((W * .22, H * .45), S['msg'][:60], font=f1, fill='white')
    return im

enc = None; box = None; swipe = None; out = sys.stdout.buffer; t0 = time.time(); last = None; lastkey = 0; n = 0
def handle(m):
    global swipe
    c, a = m['cmd'], m.get('args') or {}
    if c == 'stream':
        k = a['maxSize'] / 1920; r = lambda v: max(16, round(v * k / 16) * 16)
        S['jpeg'] = a.get('codec') != 'h264'; S.update(w=r(1920), h=r(1080), fps=a.get('fps') or 30, bit=a.get('bitrate') or 1_000_000)
    elif c == 'keyframe': S['key'] = True
    elif c in ('tap', 'longpress'):
        S['taps'].append((a['x'], a['y'], time.time())); S['log'] = f"{c} {a['x']:.3f} {a['y']:.3f}"
        S['field'] = a['x'] > .66 and .16 < a['y'] < .26
    elif c == 'swipe':
        swipe = (time.time(), a.get('durationMs', 300) / 1000, a['y1'], a['y2'], S['scroll']); S['log'] = f"swipe {a['durationMs']} ms"
        S['v'] = (a['y1'] - a['y2']) * SH / max(.05, a['durationMs'] / 1000)
    elif c == 'touch':
        if a['phase'] == 'down': S['ty'] = a['y']; swipe = None; S['v'] = 0; S['log'] = 'touch'
        elif 'ty' in S: S['scroll'] += (S['ty'] - a['y']) * SH; S['ty'] = a['y']
    elif c == 'text':
        s = list(S['text']); b = a.get('backspace', 0); s = s[:len(s) - b] if b else s; S['text'] = ''.join(s) + a.get('text', '')
    elif c == 'key':
        S['log'] = 'phím ' + a['name']
        if a['name'] == 'enter': S['text'] = ''
    elif c == 'rotate': S['land'] = a['mode'] != 'portrait'
    elif c == 'launch': S['log'] = 'mở ' + a['package']
    elif c == 'annotate':
        o = a.get('op'); col = {'red': '#e53935', 'yellow': '#ffc107', 'blue': '#1e88e5', 'green': '#43a047'}.get(a.get('color'), 'red')
        if o == 'stroke': S['guide'].append((col, a['pts'])) if a.get('start') or not S['guide'] else S['guide'][-1][1].extend(a['pts'])
        elif o == 'point': S['guide'].append((col, [[a['x'], a['y']]]))
        elif o == 'clear': S['guide'] = []
        elif o == 'msg': S['msg'] = a['text']
        elif o == 'clearmsg': S['msg'] = ''

while True:
    start = time.time()
    while True:
        try: m = inbox.get_nowait()
        except queue.Empty: break
        if m is None: sys.exit()
        handle(m)
    if swipe:
        t = (start - swipe[0]) / swipe[1]
        S['scroll'] = swipe[4] + (swipe[2] - swipe[3]) * SH * min(1, t)
        if t >= 1: swipe = None
    elif abs(S['v']) > 40 and 'ty' not in S: S['scroll'] += S['v'] / 30; S['v'] *= .92
    S['scroll'] = max(0, min(4600, S['scroll']))
    im = draw(); want = (S['w'], S['h']) if S['land'] else (S['h'], S['w'])
    if box != (want, S['fps'], S['bit']):
        box = (want, S['fps'], S['bit']); enc = av.CodecContext.create('libx264', 'w')
        enc.width, enc.height = want; enc.pix_fmt = 'yuv420p'; enc.time_base = Fraction(1, 1000); enc.framerate = Fraction(S['fps'], 1); enc.bit_rate = S['bit']; enc.gop_size = S['fps'] * 2
        enc.options = {'preset': 'ultrafast', 'tune': 'zerolatency', 'profile': 'baseline', 'level': '3.1', 'x264-params': 'repeat-headers=1:sliced-threads=0:threads=1:annexb=1'}; S['key'] = True
    if S.get('jpeg'):
        b = io.BytesIO(); im.resize(want, Image.BILINEAR).save(b, 'JPEG', quality=70); b = b'\x02' + b.getvalue()
        out.write(struct.pack('>I', len(b)) + b); out.flush(); time.sleep(max(0, .08 - (time.time() - start))); continue
    fr = av.VideoFrame.from_image(im.resize(want, Image.BILINEAR)); fr.pts = int((start - t0) * 1000)
    if S['key']: fr.pict_type = av.video.frame.PictureType.I; S['key'] = False
    for p in enc.encode(fr):
        b = bytes(p); body = b'\x05' + bytes([1 if p.is_keyframe else 0]) + struct.pack('>q', int((time.time() - t0) * 1e6)) + b
        out.write(struct.pack('>I', len(body)) + body); out.flush()
    time.sleep(max(0, 1 / S['fps'] - (time.time() - start)))
