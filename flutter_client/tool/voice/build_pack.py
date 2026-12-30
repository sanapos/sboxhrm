"""Tạo gói giọng Việt `assets/voice/vi.svp` cho SBOX KDS / POS.

Cần: giọng Piper vi_VN-vais1000-medium (.onnx + .onnx.json, rhasspy/piper-voices trên Hugging Face),
gói Python `piper-tts` 1.9.2, onnxruntime, numpy.

Dùng:
  python build_pack.py synth <giọng.onnx> <thư mục tạm> <phần i> <tổng số phần>   (chạy song song các phần)
  python build_pack.py pack <thư mục tạm> <vi.svp>        (dùng ngay, 4 bit một mẫu)
  python build_pack.py small <thư mục tạm> <giọng.sva>    (nén Opus, app bung ra thành .svp ở lần chọn đầu)

Mỗi tiếng / cụm từ được đọc giữa câu «món này, …, món kia» rồi cắt ra theo mốc thời gian của mô hình,
nhờ vậy độ dài và ngữ điệu giống khi nói liền câu (đọc riêng một tiếng thì mô hình đọc cụt).
Nguồn giọng: bộ dữ liệu VAIS-1000 (CC BY 4.0), xem NGUON-GIONG.md.
"""
import os
import re
import struct
import sys
import unicodedata

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
TEXT_DART = os.path.join(HERE, '..', '..', 'lib', 'utils', 'pos_voice_text.dart')
RATE = 16000
HOP = 256
MARK = {'1': '', '2': '\u0300', '3': '\u0301', '4': '\u0309', '5': '\u0303', '6': '\u0323'}
COMMON = 150  # vần gặp từ chừng này lần trở lên mới thu đủ sáu thanh
DIGITS = 'không một hai ba bốn năm sáu bảy tám chín'.split()

sys.path.insert(0, HERE)
from syllables import key, valid  # noqa: E402


def number(n):
    if n < 10:
        return DIGITS[n]
    t, u = divmod(n, 10)
    s = 'mười' if t == 1 else DIGITS[t] + ' mươi'
    if u == 0:
        return s
    return s + ' ' + ('mốt' if u == 1 and t > 1 else 'lăm' if u == 5 else DIGITS[u])


def dart_map(name):
    src = open(TEXT_DART, encoding='utf-8').read()
    body = re.search(r'const %s = \{(.*?)\n\};' % name, src, re.S).group(1)
    return dict(re.findall(r"'([^']+)': '([^']+)'", body))


def spell(k):
    """Khóa «hoa2» → chữ «hoà» để đưa cho bộ phiên âm."""
    base, tone = k[:-1], k[-1]
    if tone == '1':
        return base
    m = re.match('gi(?=[aăâeêioôơuưy])|qu', base)
    start = m.end() if m else 0
    vs = [i for i in range(start, len(base)) if base[i] in 'aăâeêioôơuưy']
    if not vs:
        vs = [i for i in range(len(base)) if base[i] in 'aăâeêioôơuưy']
    marked = [i for i in vs if base[i] in 'ăâêôơư']
    if marked:
        at = marked[-1]
    elif vs[-1] < len(base) - 1:
        at = vs[-1]
    elif base[start:].endswith(('oa', 'oe', 'uy')):
        at = vs[-1]
    else:
        at = vs[-2] if len(vs) > 1 else vs[-1]
    return unicodedata.normalize('NFC', base[:at + 1] + MARK[tone] + base[at + 1:])


def phonemes(voice, text):
    """Phiên âm một tiếng hoặc một cụm. Tiếng đứng riêng luôn đọc rõ, không đọc lướt như từ đệm trong câu."""
    fix = {'gi': 'di', 'qui': 'quy'}
    ph = [c for s in voice.phonemize(' '.join(fix.get(w, w) for w in text.split())) for c in s]
    return ph if ' ' in text else ['ˈ' if c == 'ˌ' else c for c in ph]


def inventory():
    foreign = dart_map('_foreign')
    out = {}

    def word(w):
        k = key(w)
        out.setdefault(k, unicodedata.normalize('NFC', w))
        return k

    for name in ('_foreign', '_letters', '_units'):
        for v in dart_map(name).values():
            for w in v.split():
                word(w)
    for line in open(os.path.join(HERE, 'phrases.txt'), encoding='utf-8'):
        if line.startswith('#'):
            continue
        for p in filter(None, (x.strip() for x in line.split('|'))):
            m = re.search(r'\{(\d+)-(\d+)\}', p)
            for n in range(int(m[1]), int(m[2]) + 1) if m else [None]:
                t = p if n is None else p[:m.start()] + number(n) + p[m.end():]
                ws = [x for w in t.lower().split() for x in foreign.get(w, w).split()]
                ks = [word(w) for w in ws]
                if len(ks) > 1:
                    out.setdefault(' '.join(ks), ' '.join(ws))
    food = set(k for k in out if ' ' not in k)
    count = {}
    for line in open(os.path.join(HERE, 'syllables.txt'), encoding='utf-8'):
        w, n = line.rstrip('\n').split('\t')
        k = key(w)
        if valid(k):
            out.setdefault(k, w)
            count[k[:-1]] = count.get(k[:-1], 0) + int(n)
    for k in list(out):
        if ' ' not in k:
            count[k[:-1]] = count.get(k[:-1], 0) + (COMMON if k in food else 0)
    # Vần hay gặp thì có đủ thanh: tên món lạ vẫn đọc đúng dấu.
    for b in sorted(b for b, n in count.items() if n >= COMMON):
        for t in ('36' if re.search('(c|ch|p|t)$', b) else '123456'):
            if valid(b + t):
                out.setdefault(b + t, spell(b + t))
    return out


def add_durations(src, dst):
    """Bản sao mô hình có thêm đầu ra «độ dài từng âm» (nút Ceil), không cần gói `onnx`."""
    b = open(src, 'rb').read()

    def rv(p):
        n = s = 0
        while True:
            c = b[p]
            p += 1
            n |= (c & 127) << s
            s += 7
            if c < 128:
                return n, p

    def wv(n):
        r = bytearray()
        while True:
            r.append((n & 127) | (128 if n > 127 else 0))
            n >>= 7
            if not n:
                return bytes(r)

    def ld(f, d):
        return wv(f << 3 | 2) + wv(len(d)) + d

    p = 0
    while p < len(b):
        q = p
        tag, p = rv(p)
        if tag & 7 == 0:
            _, p = rv(p)
        elif tag & 7 == 2:
            n, a = rv(p)
            p = a + n
            if tag >> 3 == 7:
                g = b[a:p] + ld(12, ld(1, b'/Ceil_output_0') + ld(2, ld(1, wv(8) + wv(1))))
                with open(dst, 'wb') as f:
                    f.write(b[:q] + ld(7, g) + b[p:])
                return
        else:
            p += 4 if tag & 7 == 5 else 8


def resample(a, src):
    """Đổi tần số lấy mẫu bằng FFT."""
    m = 441 * (-(-(len(a) + 441) // 441))
    f = np.fft.rfft(np.pad(a, (0, m - len(a))))
    n = m * RATE // src
    out = np.fft.irfft(f[:n // 2 + 1], n) * (n / m)
    return out[:len(a) * RATE // src]


def cut(a, lo, hi, sr=22050):
    """Cắt [lo, hi) mẫu, bỏ im lặng hai đầu, làm êm mép."""
    x = a[max(lo, 0):hi]
    w = sr // 200
    n = len(x) // w
    r = np.sqrt((x[:n * w].reshape(n, w) ** 2).mean(1))
    on = np.nonzero(r > r.max() * 0.03)[0]
    x = x[max(on[0] - 1, 0) * w:min(on[-1] + 2, n) * w].copy()
    x -= x.mean()
    fi, fo = sr // 330, sr // 80
    x[:fi] *= np.linspace(0, 1, fi)
    x[-fo:] *= np.linspace(1, 0, fo) ** 2
    return x


def level(x):
    """Đưa các tiếng về cùng độ to (bếp ồn nên để to), chặn đỉnh êm."""
    w = 160
    n = max(len(x) // w, 1)
    e = np.sort((x[:n * w].reshape(n, -1) ** 2).mean(1))[-max(n // 2, 1):].mean()
    x = x * (0.22 / max(np.sqrt(e), 1e-5))
    k = 0.7
    over = np.abs(x) > k
    x[over] = np.sign(x[over]) * (k + (0.97 - k) * np.tanh((np.abs(x[over]) - k) / (0.97 - k)))
    return x


def synth(model, tmp, part, parts):
    import onnxruntime as ort
    try:
        from piper_tts import PiperVoice
    except ImportError:
        from piper import PiperVoice
    os.makedirs(tmp, exist_ok=True)
    voice = PiperVoice.load(model)
    patched = os.path.join(tmp, f'align{part}.onnx')
    add_durations(model, patched)
    so = ort.SessionOptions()
    so.intra_op_num_threads = 3
    sess = ort.InferenceSession(patched, so, providers=['CPUExecutionProvider'])
    pre = voice.phonemize('món này,')[0] + [' ']
    post = [',', ' '] + voice.phonemize('món kia.')[0]
    # Tiếng đọc giống hệt nhau (sương / xương…) dùng chung một mảnh âm.
    groups = {}
    for k, t in inventory().items():
        ph = phonemes(voice, t)
        groups.setdefault(tuple(ph), []).append(k)
    todo = sorted(groups.items(), key=lambda g: ''.join(g[0]))[part::parts]
    clips, keys = [], []
    for ph, ks in todo:
        ids = voice.phonemes_to_ids(pre + list(ph) + post)
        n = ks[0].count(' ') + 1
        # Bếp ồn: mảnh nào mô hình đọc quá nhanh thì đọc lại chậm hơn cho rõ chữ.
        want = n * (0.15 if n == 1 and re.search('(c|ch|p|t)[36]$', ks[0]) else 0.19)
        speed = 0.95 if n == 1 else 1.0
        for _ in range(4):
            a, d = sess.run(None, {
                'input': np.array([ids], np.int64), 'input_lengths': np.array([len(ids)], np.int64),
                'scales': np.array([0.333, speed, 0.0], np.float32)})
            a, at = a.reshape(-1), np.concatenate([[0], np.cumsum(d.reshape(-1))]) * HOP
            # ids: ^ _ rồi mỗi âm kèm một «_».
            i0 = 2 + 2 * len(pre)
            i1 = i0 + 2 * len(ph)
            x = cut(a, int(at[i0]) - HOP, int(at[i1 + 1]))
            got = len(x) / voice.config.sample_rate
            if got >= want or speed >= 2.2:
                break
            speed = min(speed * max(want / got, 1.12), 2.2)
        clips.append(level(resample(x, voice.config.sample_rate)))
        keys.append('|'.join(ks) + '\t' + ''.join(ph))
    np.savez(os.path.join(tmp, f'part{part}.npz'), audio=np.concatenate(clips).astype(np.float32),
             lens=np.array([len(c) for c in clips]), keys=np.array(keys))
    os.remove(patched)
    print(part, len(clips))


IDX = np.array([-1, -1, -1, -1, 2, 4, 6, 8] * 2)
STEPS = np.array([
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88,
    97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
    724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660,
    4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
    18500, 20350, 22385, 24623, 27086, 29794, 32767])


def adpcm(clips):
    """Mã hóa mọi mảnh cùng lúc (IMA 4 bit). Trả về (mã 4 bit, tín hiệu giải mã lại)."""
    order = np.argsort([-len(c) for c in clips])
    n = len(clips)
    lens = np.array([len(clips[i]) for i in order])
    pcm = np.zeros((n, lens[0]), np.int32)
    for r, i in enumerate(order):
        pcm[r, :lens[r]] = np.clip(np.round(clips[i] * 32767), -32768, 32767)
    pred, idx = np.zeros(n, np.int64), np.zeros(n, np.int64)
    nib, dec = np.zeros(pcm.shape, np.uint8), np.zeros(pcm.shape, np.int16)
    live = np.searchsorted(-lens, -np.arange(lens[0]), side='left')
    for t in range(lens[0]):
        m = live[t]
        step = STEPS[idx[:m]]
        diff = pcm[:m, t] - pred[:m]
        sign = diff < 0
        diff = np.abs(diff)
        code, dq = np.zeros(m, np.int64), step >> 3
        for bit, sh in ((4, 0), (2, 1), (1, 2)):
            s = step >> sh
            hit = diff >= s
            code += bit * hit
            diff = diff - s * hit
            dq = dq + s * hit
        pred[:m] = np.clip(pred[:m] + np.where(sign, -dq, dq), -32768, 32767)
        code += 8 * sign
        idx[:m] = np.clip(idx[:m] + IDX[code], 0, 88)
        nib[:m, t] = code
        dec[:m, t] = pred[:m]
    out, back = [None] * n, [None] * n
    for r, i in enumerate(order):
        x = nib[r, :lens[r]]
        if len(x) % 2:
            x = np.append(x, 0)
        out[i] = (x[0::2] | (x[1::2] << 4)).astype(np.uint8).tobytes()
        back[i] = dec[r, :lens[r]]
    return out, back


def load(tmp):
    clips, keys = [], []
    for f in sorted(x for x in os.listdir(tmp) if re.fullmatch(r'part\d+\.npz', x)):
        z = np.load(os.path.join(tmp, f))
        ends = np.cumsum(z['lens'])
        clips += np.split(z['audio'], ends[:-1])
        keys += [str(k).split('\t')[0].split('|') for k in z['keys']]
    return clips, keys


def head(clips, keys):
    """Phần đầu tệp .svp: bảng khóa → vị trí trong phần âm thanh 4 bit."""
    table, off = [], 0
    for ks, c in zip(keys, clips):
        table += [(k.encode(), off, len(c)) for k in ks]
        off += (len(c) + 1) // 2
    table.sort()
    longest = max(k.count(b' ') + 1 for k, _, _ in table)
    out = b'SVP1' + struct.pack('<HBBI', RATE, longest, 0, len(table))
    return out + b''.join(bytes([len(k)]) + k + struct.pack('<II', o, n) for k, o, n in table), table


def report(clips, keys, table, dst):
    ln = np.array([len(c) for ks, c in zip(keys, clips) if ' ' not in ks[0]]) * 1000 / RATE
    print(f'mục {len(table)}, mảnh âm {len(clips)}, {sum(map(len, clips)) / RATE:.0f} giây, {os.path.getsize(dst) / 1e6:.2f} MB; '
          f'một tiếng (ms): ngắn {ln.min():.0f}, giữa {np.median(ln):.0f}, dài {ln.max():.0f}')


def pack(tmp, dst):
    clips, keys = load(tmp)
    data, back = adpcm(clips)
    h, table = head(clips, keys)
    os.makedirs(os.path.dirname(os.path.abspath(dst)), exist_ok=True)
    with open(dst, 'wb') as f:
        f.write(h + b''.join(data))
    err = [np.sqrt(np.mean((b / 32767 - c) ** 2)) / max(np.sqrt(np.mean(c ** 2)), 1e-6) for b, c in zip(back, clips)]
    report(clips, keys, table, dst)
    print(f'sai số nén giữa {np.median(err):.3f}, lớn {max(err):.3f}')


LEAD, MARK_AT, PAD = 1600, 800, 160


def ogg_packets(b):
    out, cur, p = [], b'', 0
    while p < len(b):
        n = b[p + 26]
        lace, q = b[p + 27:p + 27 + n], p + 27 + n
        for s in lace:
            cur += b[q:q + s]
            q += s
            if s < 255:
                out.append(cur)
                cur = b''
        p = q
    return out


def merge(ps, most=6):
    """Gộp tối đa [most] gói Opus 20 ms cùng kiểu thành một gói (RFC 6716, mã 3): máy Android bung nhanh hơn nhiều."""
    out, i = [], 0
    while i < len(ps):
        toc = ps[i][0]
        assert toc & 3 == 0, 'gói có nhiều khung'
        n = 1
        while n < most and i + n < len(ps) and ps[i + n][0] == toc:
            n += 1
        fs = [p[1:] for p in ps[i:i + n]]
        i += n
        if n == 1:
            out.append(bytes([toc]) + fs[0])
            continue
        size = b''.join(bytes([len(f)]) if len(f) < 252 else bytes([252 + (len(f) & 3), (len(f) - 252 - (len(f) & 3)) // 4])
                        for f in fs[:-1])
        out.append(bytes([toc | 3, 0x80 | n]) + size + b''.join(fs))
    return out


def small(tmp, dst, level=0.96):
    """Gói nén: «SVA1», mã kiểm u32, độ dài phần đầu .svp u32, phần đầu đó, số gói Opus u32, độ dài OpusHead u16,
    OpusHead, rồi mỗi gói: độ dài u16 + dữ liệu. Âm thanh: 100 ms có một tiếng «tách» ở mẫu 800 để canh vị trí,
    sau đó từng mảnh nối nhau, cách 10 ms."""
    import io
    import zlib

    import soundfile as sf
    clips, keys = load(tmp)
    h, table = head(clips, keys)
    lead = np.zeros(LEAD, np.float32)
    lead[MARK_AT - 4:MARK_AT + 5] = 0.95 * np.hanning(11)[1:-1]
    pcm = np.concatenate([lead] + [x for c in clips for x in (c, np.zeros(PAD, np.float32))] + [np.zeros(RATE // 2, np.float32)])
    f = io.BytesIO()
    sf.write(f, pcm, RATE, format='OGG', subtype='OPUS', compression_level=level)
    ps = ogg_packets(f.getvalue())
    big = merge(ps[2:])
    body = struct.pack('<I', len(h)) + h + struct.pack('<IH', len(big), len(ps[0])) + ps[0]
    body += b''.join(struct.pack('<H', len(p)) + p for p in big)
    os.makedirs(os.path.dirname(os.path.abspath(dst)), exist_ok=True)
    with open(dst, 'wb') as f:
        f.write(b'SVA1' + struct.pack('<I', zlib.crc32(body)) + body)
    report(clips, keys, table, dst)
    print(f'{len(ps) - 2} khung, gộp còn {len(big)} gói')


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8')
    if sys.argv[1] == 'synth':
        synth(sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5]))
    elif sys.argv[1] in ('pack', 'small'):
        {'pack': pack, 'small': small}[sys.argv[1]](sys.argv[2], sys.argv[3])
    else:
        inv = inventory()
        print(len(inv), sum(' ' in k for k in inv))
