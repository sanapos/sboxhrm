// Máy khách giả cho màn hỗ trợ từ xa. Chạy: node agent.mjs <thư mục máy chủ sbox-hotro> <cổng> <khoá thử> [sdk] [h264 | jpeg]
// In ra đường dẫn vào (đưa vào -Page của tool/build-apk.ps1). Phím trong tệp lệnh: xem cuối tệp.
import { createRequire } from 'node:module';
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const [srv, port, secret, sdk = '25', codec = 'h264'] = process.argv.slice(2);
const WebSocket = createRequire(path.join(srv, 'package.json'))('ws');
const here = path.dirname(fileURLToPath(import.meta.url));
const fp = 'ab'.repeat(32), sid = '0123456789abcdef';
const ticket = (kind) => {
  const b = Buffer.from(JSON.stringify({ kind, fp, sid, exp: Math.floor(Date.now() / 1000) + 86400 * 3, u: 'thu', n: 'Quán Cà phê Sớm Mai' })).toString('base64url');
  return `${b}.${crypto.createHmac('sha256', secret).update(b).digest('hex')}`;
};
const ip = Object.values(os.networkInterfaces()).flat().find((n) => n.family === 'IPv4' && !n.internal)?.address ?? '127.0.0.1';
console.log(`PAGE http://${process.env.HOST_IP ?? ip}:${port}/?device=sup-${fp.slice(0, 12)}-${sid.slice(0, 8)}#ht=${ticket('web')}`);

const py = spawn('python', [path.join(here, 'screen.py')], { stdio: ['pipe', 'pipe', 'inherit'] });
const tell = (m) => py.stdin.write(`${JSON.stringify(m)}\n`);
let ws, live = false, buf = Buffer.alloc(0), rotation = 'auto', land = true;
py.stdout.on('data', (d) => {
  buf = Buffer.concat([buf, d]);
  while (buf.length >= 4 && buf.length >= 4 + buf.readUInt32BE(0)) {
    const n = buf.readUInt32BE(0);
    if (live && ws?.readyState === 1) ws.send(buf.subarray(4, 4 + n));
    buf = buf.subarray(4 + n);
  }
});
const status = () => {
  const [w, h] = land ? [1920, 1080] : [1080, 1920];
  return { battery: 100, charging: true, accessibility: true, projection: true, landscape: land, rotationMode: rotation, navBar: { side: 'bottom', size: 72, w, h }, statusBar: { size: 48, w, h } };
};
function connect() {
  ws = new WebSocket(`ws://127.0.0.1:${port}/ws/agent`, { headers: { 'x-support-ticket': ticket('dev') } });
  ws.on('open', () => {
    ws.send(JSON.stringify({ type: 'hello', deviceId: 'x', model: 'T2', manufacturer: 'SUNMI', android: '7.1.1', sdk: Number(sdk), screen: { w: 1920, h: 1080 }, appVersion: '1.0.5', codecs: codec === 'h264' ? ['h264'] : [] }));
    ws.send(JSON.stringify({ type: 'status', status: status() }));
  });
  ws.on('message', (raw) => {
    const m = JSON.parse(raw);
    if (m.type === 'stream') {
      console.log('stream', m.mode, m.codec, m.maxSize);
      live = m.mode === 'live';
      if (live) tell({ cmd: 'stream', args: m }), tell({ cmd: 'keyframe' });
    } else if (m.type === 'keyframe') tell({ cmd: 'keyframe' });
    else if (m.type === 'cmd') {
      console.log(Date.now() % 1e7, m.cmd, JSON.stringify(m.args));
      const r = { type: 'result', reqId: m.reqId, ok: true, data: null };
      if (m.cmd === 'touch' && Number(sdk) < 26) Object.assign(r, { ok: false, error: 'Kéo theo thời gian thực cần Android 8 trở lên' });
      else if (m.cmd === 'apps') r.data = [{ package: 'com.sboxpos', label: 'SBOX POS' }, { package: 'com.android.settings', label: 'Cài đặt' }, { package: 'com.android.chrome', label: 'Chrome' }];
      else tell(m);
      if (m.cmd === 'rotate') { rotation = m.args.mode; land = rotation !== 'portrait'; ws.send(JSON.stringify({ type: 'status', status: status() })); }
      ws.send(JSON.stringify(r));
      if (m.cmd === 'supportend') { ended = true; ws.close(); }
    }
  });
  ws.on('close', () => { console.log('rớt'); if (!ended) setTimeout(connect, off ? 1e9 : 1500); });
  ws.on('error', (e) => console.log('lỗi', e.message));
}
let ended = false, off = false;
connect();
// Ghi chữ vào tệp lenh.txt cạnh thư mục chạy: "drop <giây>" rớt mạng, "back" vào lại.
setInterval(() => {
  if (!fs.existsSync('lenh.txt')) return;
  const [c, a] = fs.readFileSync('lenh.txt', 'utf8').trim().split(' ');
  fs.unlinkSync('lenh.txt');
  if (c === 'drop') { off = true; ws.close(); setTimeout(() => { off = false; ended = false; connect(); }, Number(a) * 1000); }
  if (c === 'back') { ended = false; connect(); }
}, 300);
