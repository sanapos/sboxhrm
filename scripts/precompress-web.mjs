// Nén sẵn tệp web (brotli mức cao nhất + gzip mức 9) đặt cạnh tệp gốc: a.js → a.js.br, a.js.gz.
// nginx.conf phát thẳng bản nén này nên máy chủ không phải nén lại 23 MB cho từng khách.
//
//   node scripts/precompress-web.mjs <thư mục web>
//
// KHÔNG nén các tệp còn bị sửa sau khi đưa lên máy chủ (config.js, index.html, home.html… — xem _deploy_flutter_web_only.sh):
// bản .br sẽ mang nội dung cũ.
import { readdir, readFile, writeFile, stat, utimes, rm } from 'node:fs/promises';
import { join, relative, sep } from 'node:path';
import { availableParallelism } from 'node:os';
import zlib from 'node:zlib';
import { promisify } from 'node:util';

const root = process.argv[2];
if (!root) { console.error('Cách dùng: node precompress-web.mjs <thư mục web>'); process.exit(2); }

const br = promisify(zlib.brotliCompress), gz = promisify(zlib.gzip);
const EXT = /\.(js|wasm|json|ttf|otf)$/i;
const SKIP = new Set(['config.js', 'flutter_bootstrap.js', 'flutter_service_worker.js', 'version.json', 'manifest.json', 'manifest-pos.json']);

const files = [];
async function walk(d) {
  for (const e of await readdir(d, { withFileTypes: true })) {
    const p = join(d, e.name);
    if (e.isDirectory()) await walk(p);
    else if (/\.(br|gz)$/.test(e.name)) await rm(p); // bản nén của lần dựng trước
    else if (EXT.test(e.name) && !(d === root && SKIP.has(e.name))) files.push({ p, size: (await stat(p)).size });
  }
}
await walk(root);
const work = files.filter((f) => f.size >= 1024).sort((a, b) => b.size - a.size);

const t0 = Date.now();
let raw = 0, nBr = 0, nGz = 0, i = 0;
async function worker() {
  while (i < work.length) {
    const f = work[i++];
    const buf = await readFile(f.p), st = await stat(f.p);
    const [b, g] = await Promise.all([
      br(buf, { params: {
        [zlib.constants.BROTLI_PARAM_QUALITY]: 11,
        [zlib.constants.BROTLI_PARAM_LGWIN]: 24,
        [zlib.constants.BROTLI_PARAM_SIZE_HINT]: buf.length,
      } }),
      gz(buf, { level: 9 }),
    ]);
    raw += buf.length;
    // Tệp không nhỏ đi đáng kể (đã nén sẵn bên trong) thì để nginx phát bản gốc.
    for (const [ext, out] of [['.br', b], ['.gz', g]]) {
      if (out.length > buf.length * 0.95) continue;
      await writeFile(f.p + ext, out);
      await utimes(f.p + ext, st.atime, st.mtime);
      if (ext === '.br') nBr += out.length; else nGz += out.length;
    }
    if (f.size > 1e6)
      console.log(`  ${relative(root, f.p).split(sep).join('/')}: ${(buf.length / 1048576).toFixed(1)} MB → br ${(b.length / 1048576).toFixed(2)} MB, gz ${(g.length / 1048576).toFixed(2)} MB`);
  }
}
await Promise.all(Array.from({ length: Math.max(2, Math.min(6, availableParallelism() - 2)) }, worker));
const mb = (n) => (n / 1048576).toFixed(1);
console.log(`Nén sẵn ${work.length} tệp: ${mb(raw)} MB → br ${mb(nBr)} MB, gz ${mb(nGz)} MB (${((Date.now() - t0) / 1000).toFixed(0)} giây)`);
