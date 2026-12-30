"""Gom các tiếng Việt cần có trong gói giọng.

Dùng: python syllables.py <thư mục nguồn...> > syllables.txt
Mỗi dòng: chữ viết đại diện + TAB + số lần gặp. Khóa giống posVoiceSyllableKey ở pos_voice_text.dart.
"""
import collections
import os
import re
import sys
import unicodedata

TONE = {'\u0300': '2', '\u0301': '3', '\u0309': '4', '\u0303': '5', '\u0323': '6'}
ONSETS = ('ngh|ng|nh|gh|gi|kh|ph|th|tr|ch|qu|[bcdđghklmnprstvx]').split('|')
ONSET_RE = '(?:ngh|ng|nh|gh|gi|kh|ph|th|tr|ch|qu|b|c|d|đ|g|h|k|l|m|n|p|r|s|t|v|x)?'
# Vần tiếng Việt (viết không dấu thanh).
RIMES = set((
    'a ac ach ai am an ang anh ao ap at au ay ă ăc ăm ăn ăng ăp ăt âc âm ân âng âp ât âu ây '
    'e ec em en eng eo ep et ê êch êm ên ênh êp êt êu i ia ich iêc iêm iên iêng iêp iêt iêu im in inh ip it iu '
    'o oa oac oach oai oam oan oang oanh oao oap oat oay oăc oăm oăn oăng oăt oc oe oen oeo oet oi om on ong ooc oong op ot '
    'ô ôc ôi ôm ôn ông ôp ôt ơ ơi ơm ơn ơp ơt u ua uân uâng uât uây uc uê uêch uênh ui um un ung uôc uôi uôm uôn uông uôt uơ up ut '
    'uy uya uych uyên uyêt uynh uyt uyu uyn uynh ư ưa ưc ưi ưng ươc ươi ươm ươn ương ươp ươt ươu ưt ưu ưn ưm '
    'y yêm yên yêng yêt yêu ynh yt'
).split())


def key(word):
    s = unicodedata.normalize('NFD', word.lower())
    tone = '1'
    out = []
    for ch in s:
        if ch in TONE:
            tone = TONE[ch]
        else:
            out.append(ch)
    return unicodedata.normalize('NFC', ''.join(out)) + tone


def valid(k):
    base, tone = k[:-1], k[-1]
    # «ge», «gê», «gy» viết sai chính tả (phải là gh), «ci», «ke» thì vẫn đọc được.
    if re.match('g[eêy]', base):
        return False
    m = re.fullmatch('(' + ONSET_RE + ')(.+)', base)
    if not m:
        return False
    onset, rime = m.groups()
    cands = {(onset, rime)}
    if onset in ('gi', 'qu'):
        cands.add((onset[0], onset[1] + rime))
    if base == 'gi':
        return True
    if not any(r in RIMES or (o == 'gi' and 'i' + r in RIMES) or (o == 'qu' and 'u' + r in RIMES) for o, r in cands):
        return False
    # Vần tắc chỉ đi với thanh sắc và nặng.
    if re.search('(c|ch|p|t)$', rime) and tone not in '36':
        return False
    return True


def main():
    count = collections.Counter()
    spell = {}
    word = re.compile('[a-zà-ỹđăâêôơư\u0300-\u0323]+', re.I)
    for root in sys.argv[1:]:
        for d, dirs, files in os.walk(root):
            dirs[:] = [x for x in dirs if x not in ('build', 'bin', 'obj', '.dart_tool', '.git', 'node_modules')]
            for f in files:
                if not f.endswith(('.dart', '.cs', '.md', '.json', '.txt', '.html')):
                    continue
                try:
                    text = open(os.path.join(d, f), encoding='utf-8').read()
                except (UnicodeDecodeError, OSError):
                    continue
                for w in word.findall(unicodedata.normalize('NFC', text)):
                    if len(w) > 7:
                        continue
                    k = key(w)
                    if valid(k):
                        count[k] += 1
                        spell.setdefault(k, w.lower())
    sys.stdout.reconfigure(encoding='utf-8')
    for k, n in count.most_common():
        print(f'{spell[k]}\t{n}')


if __name__ == '__main__':
    main()
