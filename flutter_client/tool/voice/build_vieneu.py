"""Tạo các mảnh âm cho gói giọng từ VieNeu-TTS v3 Turbo (Apache 2.0): nam / nữ, miền Bắc / miền Nam.

  python build_vieneu.py <thư mục mô hình> <giọng Piper .onnx> <tên giọng> <thư mục tạm> <phần i> <tổng số phần> [tệp khóa]
  python build_vieneu.py <thư mục mô hình> <giọng Piper .onnx> <tên giọng> <thư mục tạm> redo [số ngẫu nhiên]   (đọc lại tiếng chưa đạt)

Mô hình này đọc tự nhiên hơn Piper nhưng không cho biết mốc từng tiếng, đôi khi đọc lặp hay nuốt chữ. Vì vậy mỗi tiếng
được đọc giữa câu «món này, …, món kia» (mỗi câu vài tiếng), rồi so với cùng câu do Piper đọc (đã biết mốc) để cắt đúng chỗ; mảnh nào không
khớp thì đọc lại. Kết quả là các tệp part*.npz như build_pack.py, đóng gói bằng `build_pack.py pack`.
"""
import os
import re
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import build_pack as bp  # noqa: E402

SR = 16000
HOPF = 80  # 5 ms


def _mel(sr=SR, n=512, bands=26, lo=80, hi=7000):
    f = lambda h: 2595 * np.log10(1 + h / 700)  # noqa: E731
    p = 700 * (10 ** (np.linspace(f(lo), f(hi), bands + 2) / 2595) - 1)
    k = np.arange(n // 2 + 1) * sr / n
    return np.array([np.clip(np.minimum((k - p[i]) / (p[i + 1] - p[i]), (p[i + 2] - k) / (p[i + 2] - p[i + 1])), 0, None)
                     for i in range(bands)])


MEL = _mel()
DCT = np.cos(np.pi / 26 * (np.arange(26) + 0.5)[None] * np.arange(13)[:, None])


def feats(x):
    """13 hệ số phổ + độ biến thiên, đã chuẩn hóa theo người nói (chỉ lấy đoạn có tiếng)."""
    n = max((len(x) - 400) // HOPF + 1, 1)
    x = np.pad(x, (0, max(0, 400 + (n - 1) * HOPF - len(x))))
    fr = x[np.arange(400)[None] + HOPF * np.arange(n)[:, None]] * np.hanning(400)
    m = np.log((np.abs(np.fft.rfft(fr, 512)) ** 2) @ MEL.T + 1e-7)
    e = m.mean(1)
    on = e > e.max() - 7
    c = m @ DCT.T
    c = (c - c[on].mean(0)) / (c[on].std(0) + 1e-3)
    c[:, 0] *= 1.5
    d = np.zeros_like(c)
    d[2:-2] = (c[4:] - c[:-4]) / 2
    return np.concatenate([c, d], 1)


def dtw(a, b):
    """Khớp hai chuỗi đặc trưng. Trả về bảng «khung a → khung b» và giá từng khung a."""
    import numba

    @numba.njit(cache=True)
    def run(c):
        n, m = c.shape
        g = np.full((n + 1, m + 1), 1e18)
        g[0, 0] = 0
        w = np.zeros((n + 1, m + 1), np.int8)
        for i in range(1, n + 1):
            for j in range(1, m + 1):
                v, k = g[i - 1, j - 1], 0
                if g[i - 1, j] + 0.3 < v:
                    v, k = g[i - 1, j] + 0.3, 1
                if g[i, j - 1] + 0.3 < v:
                    v, k = g[i, j - 1] + 0.3, 2
                g[i, j] = v + c[i - 1, j - 1]
                w[i, j] = k
        lo = np.full(n, 1 << 30)
        hi = np.zeros(n, np.int64)
        cost = np.zeros(n)
        cnt = np.zeros(n)
        i, j = n, m
        while i > 0 and j > 0:
            lo[i - 1] = min(lo[i - 1], j - 1)
            hi[i - 1] = max(hi[i - 1], j - 1)
            cost[i - 1] += c[i - 1, j - 1]
            cnt[i - 1] += 1
            k = w[i, j]
            if k != 2:
                i -= 1
            if k != 1:
                j -= 1
        return lo, hi, cost / np.maximum(cnt, 1)

    global _RUN
    if _RUN is None:
        _RUN = run
    c = np.sqrt(np.maximum((a ** 2).sum(1)[:, None] + (b ** 2).sum(1)[None] - 2 * a @ b.T, 0))
    return _RUN(c)


_RUN = None


def loud(x, w=HOPF):
    n = len(x) // w
    r = 10 * np.log10((x[:n * w].reshape(n, w) ** 2).mean(1) + 1e-9)
    return r - r.max()


def bursts(x, floor=-36, gap=9):
    """Các cụm có tiếng (theo khung 5 ms), cách nhau ít nhất [gap] khung im lặng."""
    on = np.nonzero(loud(x) > floor)[0]
    if len(on) == 0:
        return []
    cutat = np.nonzero(np.diff(on) > gap)[0]
    s = np.concatenate([[on[0]], on[cutat + 1]])
    e = np.concatenate([on[cutat], [on[-1]]]) + 1
    return [(int(p), int(q)) for p, q in zip(s, e) if q - p >= 5]


class Ref:
    """Piper đọc cùng câu, kèm mốc từng đoạn giữa hai dấu phẩy."""

    def __init__(self, model, tmp):
        import onnxruntime as ort
        try:
            from piper_tts import PiperVoice
        except ImportError:
            from piper import PiperVoice
        self.v = PiperVoice.load(model)
        p = os.path.join(tmp, f'align-{os.getpid()}.onnx')
        bp.add_durations(model, p)
        so = ort.SessionOptions()
        so.intra_op_num_threads = 2
        so.add_session_config_entry('session.intra_op.allow_spinning', '0')
        self.s = ort.InferenceSession(p, so, providers=['CPUExecutionProvider'])
        self.patched = p

    def say(self, parts):
        ph, marks = [], []
        for i, t in enumerate(parts):
            if i:
                ph += [',', ' ']
            a = len(ph)
            ph += bp.phonemes(self.v, t)
            marks.append((a, len(ph)))
        ids = self.v.phonemes_to_ids(ph + ['.'])
        a, d = self.s.run(None, {'input': np.array([ids], np.int64), 'input_lengths': np.array([len(ids)], np.int64),
                                 'scales': np.array([0.333, 1.1, 0.0], np.float32)})
        at = np.concatenate([[0], np.cumsum(d.reshape(-1))]) * bp.HOP * SR / self.v.config.sample_rate
        return bp.resample(a.reshape(-1), self.v.config.sample_rate), [(at[2 + 2 * p], at[2 + 2 * q]) for p, q in marks]


def split(x, ref, marks):
    """Cắt câu [x] theo mốc của câu mẫu. Mỗi đoạn: (đầu, cuối, giá khớp) theo mẫu, hoặc None nếu không tách rời."""
    lo, hi, cost = dtw(feats(ref), feats(x))
    bs = bursts(x)
    lr = loud(ref)
    out = []
    n = len(lo)
    for p, q in marks:
        fr = np.arange(int(p / HOPF), min(int(q / HOPF) + 1, n))
        fr = fr[lr[np.minimum(fr, len(lr) - 1)] > -30]
        if len(fr) < 4:
            out.append(None)
            continue
        a, b = lo[fr[1]], hi[fr[-2]]
        mid = [(s, e) for s, e in bs if min(e, b) - max(s, a) > 0.4 * min(e - s, b - a + 1)]
        out.append((mid[0][0], mid[-1][1], float(np.mean(cost[fr])), mid) if mid else None)
    return out, bs


def pitch(x):
    """Đường cao độ (nửa cung) của phần có thanh."""
    out = []
    for i in range(0, len(x) - 640, 160):
        w = x[i:i + 640] * np.hanning(640)
        c = np.fft.irfft(np.abs(np.fft.rfft(w, 2048)) ** 2)[:400]
        k = 40 + int(np.argmax(c[40:230]))
        if c[0] > 1e-3 and c[k] > 0.45 * c[0]:
            out.append(12 * np.log2(SR / k / 100))
    return np.array(out)


def shape(x):
    p = pitch(x)
    return np.interp(np.linspace(0, 1, 5), np.linspace(0, 1, len(p)), p) if len(p) >= 8 else None


class Voice:
    """Một giọng VieNeu. [root]: thư mục có turbo/onnx, moss và lib (gói vieneu)."""

    def __init__(self, root, name, threads):
        sys.path.insert(0, os.path.join(root, 'lib'))
        os.environ['HF_HUB_OFFLINE'] = '1'
        import vieneu._v3_turbo_engine.onnx_runtime_lite as rt
        from vieneu import v3turbo
        init = rt.OnnxV3LiteEngine.__init__

        def local(self, *a, **k):
            k['codec_dir'] = os.path.join(root, 'moss')
            init(self, *a, **k)

        rt.OnnxV3LiteEngine.__init__ = local
        self.t = v3turbo.V3TurboVieNeuTTS(backbone_repo=os.path.join(root, 'turbo'),
                                          onnx_dir=os.path.join(root, 'turbo', 'onnx'),
                                          backend='onnx', device='cpu', threads=threads)
        self.codes = np.array(self.t.get_preset_voice(name)['codes'], np.int64)
        self.phonemize = lambda s: v3turbo._phonemize(s, None).rstrip('.')

    def say(self, phonemes, temperature=0.6):
        from scipy.signal import resample_poly
        a = self.t.engine.infer(phonemes=phonemes, ref_codes=self.codes, temperature=temperature)
        return resample_poly(a, 1, 3)


TONES = {'ɜ': '3', '2': '2', '4': '4', '5': '5', '6': '6'}


def tone(ph):
    m = re.findall('[ɜ2456]', ph)
    return TONES[m[-1]] if m else '1'


def make(voice, ref, items, group=5, rounds=6, log=print, seed=0):
    """[items]: phiên âm → chữ. Trả về phiên âm → (âm thanh, điểm). Điểm càng nhỏ càng khớp; ≥ 50 là chưa đạt."""
    rnd = np.random.default_rng(seed)
    np.random.seed(seed)
    best, todo, t0 = {}, list(items), time.time()  # phiên âm → (âm thanh, giá khớp, đường cao độ)
    norm, wide = {}, {}

    def score(k, c):
        """Giá khớp với câu mẫu, cộng phạt khi thanh điệu lệch hẳn so với các tiếng cùng thanh của giọng này."""
        z = tone(k)
        if c[2] is None or ' ' in k or z not in norm:
            return c[1]
        return c[1] + 0.5 * max(0, np.abs(c[2] - norm[z]).mean() - wide[z])

    for r in range(rounds):
        rnd.shuffle(todo)
        size = group if r < 2 else 1
        for i in range(0, len(todo), size):
            ks = todo[i:i + size]
            parts = ['món này', *(items[k] for k in ks), 'món kia']
            a, marks = ref.say(parts)
            x = voice.say(', '.join([PRE, *ks, POST]) + '.')
            if len(x) < SR // 2:
                continue
            seg, bs = split(x, a, marks)
            extra = 50 if len(bs) > len(parts) + sum(items[q].count(' ') for q in ks) + 2 else 0  # đọc lặp, thêm chữ
            for j, k in enumerate(ks, 1):
                s = seg[j]
                if s is None:
                    continue
                n = items[k].count(' ') + 1
                want = (marks[j][1] - marks[j][0]) / SR
                got = (s[1] - s[0]) * HOPF / SR
                bad = extra
                if seg[j - 1] and seg[j - 1][1] > s[0] or seg[j + 1] and seg[j + 1][0] < s[1]:
                    bad += 100  # dính với đoạn bên cạnh
                if n == 1 and len(s[3]) > 1 or not 0.55 * want < got < max(1.9 * want, want + 0.12):
                    bad += 100
                y = cut16(x, max(s[0] * HOPF - 240, 0), s[1] * HOPF + 320)
                c = (y, s[2] + bad, shape(y) if n == 1 else None)
                if k not in best or score(k, c) < score(k, best[k]):
                    best[k] = c
        for z in '123456':
            f = np.array([c[2] for k, c in best.items() if c[2] is not None and c[1] < 50 and tone(k) == z])
            if len(f) >= 15:
                norm[z] = np.median(f, 0)
                d = np.abs(f - norm[z]).mean(1)
                wide[z] = np.median(d) + 2 * np.median(np.abs(d - np.median(d))) * 1.48
        sc = {k: score(k, c) for k, c in best.items()}
        ok = np.array([v for v in sc.values() if v < 50])
        limit = np.median(ok) + 2.2 * np.median(np.abs(ok - np.median(ok))) * 1.48 if len(ok) else 0
        todo = [k for k in items if sc.get(k, 999) > limit]
        log(f'vòng {r}: còn {len(todo)}/{len(items)} cần đọc lại, ngưỡng {limit:.2f}, {time.time() - t0:.0f}s')
        if not todo:
            break
    log(' '.join(f'thanh {z}: {np.round(v, 1).tolist()}' for z, v in norm.items()))
    return {k: (c[0], score(k, c)) for k, c in best.items()}


PRE = POST = ''


def cut16(x, lo, hi):
    y = bp.cut(x, lo, hi, SR)
    return bp.level(y)


# Chữ mô hình đọc hỏng khi đứng một mình → cách viết khác đọc y như vậy.
FIX = {'atiso': 'a ti sô', 'trà atiso': 'trà a ti sô', 'kôn': 'côn', 'gi': 'di', 'ă': 'á', 'ằ': 'à', 'ắ': 'á', 'ẳ': 'ả', 'ẵ': 'ã',
       'ặ': 'ạ'}


def groups(voice):
    """Những tiếng mô hình đọc giống hệt nhau (sương / xương…) dùng chung một mảnh âm."""
    out = {}
    for k, t in bp.inventory().items():
        t = FIX.get(t, t)
        p = voice.phonemize(t)
        # Vài tiếng không có thật (nyêu…) mà bộ phiên âm không nhận: bỏ, app tự đọc bằng tiếng gần nhất.
        if '.' not in p and p.count(' ') == t.count(' '):
            out.setdefault(p, []).append((k, t))
    return out


def main(root, piper, name, tmp, part, parts, only=None, threads=2):
    global PRE, POST
    os.makedirs(tmp, exist_ok=True)
    out = os.path.join(tmp, f'part{part}.npz')
    if os.path.exists(out):
        return
    if os.name == 'nt':  # chạy lâu: nhường máy cho việc khác
        import ctypes
        ctypes.windll.kernel32.SetPriorityClass(ctypes.windll.kernel32.GetCurrentProcess(), 0x4000)
    voice, ref = Voice(root, name, threads), Ref(piper, tmp)
    PRE, POST = voice.phonemize('món này'), voice.phonemize('món kia')
    gs = groups(voice)
    if only:
        gs = {p: ks for p, ks in gs.items() if any(k in only for k, _ in ks)}
    mine = dict(sorted(gs.items())[part::parts])
    try:
        best = make(voice, ref, {p: ks[0][1] for p, ks in mine.items()}, seed=part,
                    log=lambda s: print(part, s, flush=True))
    finally:
        os.remove(ref.patched)
    ps = [p for p in mine if p in best]
    np.savez(out, audio=np.concatenate([best[p][0] for p in ps]).astype(np.float32),
             lens=np.array([len(best[p][0]) for p in ps]), score=np.array([best[p][1] for p in ps]),
             keys=np.array(['|'.join(k for k, _ in mine[p]) + '\t' + p for p in ps]))
    print(part, 'xong', len(ps), '/', len(mine), 'chưa đạt', [mine[p][0][1] for p in ps if best[p][1] >= 50][:40], flush=True)


def redo(root, piper, name, tmp, seed=77, rounds=14, threads=2):
    """Đọc lại những tiếng chưa đạt trong các part*.npz, kèm một ít tiếng khác để có đường thanh điệu mà so."""
    global PRE, POST
    voice, ref = Voice(root, name, threads), Ref(piper, tmp)
    PRE, POST = voice.phonemize('món này'), voice.phonemize('món kia')
    text = {p: ks[0][1] for p, ks in groups(voice).items()}
    fs = sorted(os.path.join(tmp, f) for f in os.listdir(tmp) if re.fullmatch(r'part\d+\.npz', f))
    zs = [dict(np.load(f)) for f in fs]
    ph = [str(k).split('\t')[1] for z in zs for k in z['keys']]
    sc = np.concatenate([z['score'] for z in zs])
    bad = [p for p, s in zip(ph, sc) if s >= 50]
    if bad:
        good = [p for p, s in zip(ph, sc) if s < 50 and ' ' not in p]
        some = [p for t in '123456' for p in np.random.default_rng(1).permutation([g for g in good if tone(g) == t])[:18]]
        try:
            best = make(voice, ref, {p: text[p] for p in [*bad, *some]}, rounds=rounds, seed=int(seed),
                        log=lambda s: print(s, flush=True))
        finally:
            os.remove(ref.patched)
        best = {p: best[p] for p in bad if p in best and best[p][1] < 50}
        for f, z in zip(fs, zs):
            ps = [str(k).split('\t')[1] for k in z['keys']]
            if not any(p in best for p in ps):
                continue
            clips = np.split(z['audio'], np.cumsum(z['lens'])[:-1])
            clips = [best[p][0].astype(np.float32) if p in best else c for p, c in zip(ps, clips)]
            np.savez(f, audio=np.concatenate(clips), lens=np.array([len(c) for c in clips]), keys=z['keys'],
                     score=np.array([best[p][1] if p in best else s for p, s in zip(ps, z['score'])]))
        print('đọc lại được', len(best), '/', len(bad), '; còn', [text[p] for p in bad if p not in best], flush=True)


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8')
    a = sys.argv[1:]
    if a[4:5] == ['redo']:
        redo(*a[:4], *a[5:6])
        sys.exit()
    main(a[0], a[1], a[2], a[3], int(a[4]), int(a[5]), set(open(a[6], encoding='utf-8').read().split('\n')) if len(a) > 6 else None)
