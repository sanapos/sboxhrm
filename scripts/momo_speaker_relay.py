#!/usr/bin/env python3
"""
MoMo Speaker MQTT relay — deploy trên server SBOX.

ESP32 (vá ROM) gửi MQTT thô → relay → bridge WSS tới MoMo thật + POST webhook SBOX API.

Chạy:  python3 momo_speaker_relay.py
Env:
  SBOX_API          URL API (mặc định http://127.0.0.1:5000)
  RELAY_PORT        cổng lắng nghe (mặc định 9094)
  LOG_PACKETS       1 = in payload PUBLISH (mặc định 0, chỉ in tóm tắt)
"""

import socket, ssl, struct, threading, time, json, os, sys, base64
import urllib.request, urllib.error
from datetime import datetime, timezone

LISTEN_ADDR = "0.0.0.0"
LISTEN_PORT = int(os.environ.get("RELAY_PORT", "9094"))

SBOX_API = os.environ.get("SBOX_API", "http://127.0.0.1:5000")
LOG_PACKETS = os.environ.get("LOG_PACKETS", "0") == "1"

MOMO_IP   = "58.84.1.84"
MOMO_PORT = 9094
WS_PATH   = "/mqtt"
WS_HOST   = "mqttcd.momo.vn"

_active = 0
_lock = threading.Lock()

def log(tag, msg):
    print(f"[{time.strftime('%H:%M:%S')}] [{tag}] {msg}", flush=True)

def forward_to_sbox(sync_data):
    try:
        body = json.dumps(sync_data, separators=(",", ":")).encode("utf-8")
        url = f"{SBOX_API}/api/webhooks/payment/momo"
        req = urllib.request.Request(url, data=body, method="POST",
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            result = resp.read().decode("utf-8", "replace")
            log("SBOX", f"POST {url} => {resp.status} {result[:200]}")
    except urllib.error.HTTPError as e:
        log("SBOX", f"HTTP {e.code}: {e.read().decode('utf-8','replace')[:200]}")
    except Exception as e:
        log("SBOX", f"forward error: {e!r}")

# ---------- MQTT helpers ----------
def parse_utf8(buf, pos):
    if pos + 2 > len(buf): return None, pos
    n = struct.unpack("!H", buf[pos:pos+2])[0]; pos += 2
    if pos + n > len(buf): return None, pos
    return buf[pos:pos+n].decode("utf-8", "replace"), pos + n

TYPE_NAMES = {1:"CONNECT",2:"CONNACK",3:"PUBLISH",4:"PUBACK",5:"PUBREC",6:"PUBREL",
              7:"PUBCOMP",8:"SUBSCRIBE",9:"SUBACK",10:"UNSUBSCRIBE",11:"UNSUBACK",
              12:"PINGREQ",13:"PINGRESP",14:"DISCONNECT"}

def on_mqtt_packet(direction, fixed, body):
    ptype = (fixed >> 4) & 0x0F
    name = TYPE_NAMES.get(ptype, f"?{ptype}")

    if ptype == 1:
        pos = 0
        _, pos = parse_utf8(body, pos)
        pos += 2  # level + flags
        ka = struct.unpack("!H", body[pos:pos+2])[0]; pos += 2
        cid, pos = parse_utf8(body, pos)
        log("MQTT", f"[{direction}] CONNECT client={cid} keepalive={ka}")
    elif ptype == 2:
        rc = body[1] if len(body) >= 2 else -1
        log("MQTT", f"[{direction}] CONNACK rc={rc}")
    elif ptype == 3:
        topic, pos = parse_utf8(body, 0)
        qos = (fixed >> 1) & 0x03
        if qos > 0 and pos + 2 <= len(body): pos += 2
        payload_bytes = body[pos:]
        payload_str = payload_bytes.decode("utf-8", "replace")

        if direction == "momo->spk" and "SOUND_BOX" in (topic or "") and "REPLY" not in (topic or ""):
            try:
                pub = json.loads(payload_str)
                sync_data = pub.get("syncData")
                if isinstance(sync_data, str):
                    sync_data = json.loads(sync_data)
                money = sync_data.get("money", "?") if sync_data else "?"
                tran_id = sync_data.get("tran_id", "?") if sync_data else "?"
                log("PAY", f"*** {money} dong, tran_id={tran_id} ***")
                if sync_data and sync_data.get("money"):
                    threading.Thread(target=forward_to_sbox, args=(sync_data,), daemon=True).start()
            except Exception as e:
                log("PAY", f"parse error: {e!r}")
        elif LOG_PACKETS:
            log("MQTT", f"[{direction}] PUBLISH topic={topic} ({len(payload_bytes)}B)")
    elif ptype in (12, 13):
        pass  # ping/pong — quiet
    elif LOG_PACKETS:
        log("MQTT", f"[{direction}] {name} ({len(body)}B)")

class MqttFramer:
    def __init__(self): self.buf = bytearray()
    def feed(self, data):
        self.buf.extend(data)
        out = []
        while True:
            if len(self.buf) < 2: break
            rl = 0; mult = 1; idx = 1; ok = False
            while idx < len(self.buf):
                b = self.buf[idx]; rl += (b & 0x7F) * mult; idx += 1
                if (b & 0x80) == 0: ok = True; break
                mult *= 128
            if not ok: break
            total = idx + rl
            if len(self.buf) < total: break
            pkt = bytes(self.buf[:total]); del self.buf[:total]
            out.append((pkt[0], pkt[idx:total]))
        return out

# ---------- WebSocket ----------
def ws_handshake(sock):
    key = base64.b64encode(os.urandom(16)).decode()
    req = (f"GET {WS_PATH} HTTP/1.1\r\n"
           f"Host: {WS_HOST}\r\n"
           f"Upgrade: websocket\r\n"
           f"Connection: Upgrade\r\n"
           f"Sec-WebSocket-Key: {key}\r\n"
           f"Sec-WebSocket-Version: 13\r\n"
           f"Sec-WebSocket-Protocol: mqtt\r\n\r\n")
    sock.sendall(req.encode())
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = sock.recv(1024)
        if not chunk: raise ConnectionError("WS handshake: upstream closed")
        data += chunk
    head, _, rest = data.partition(b"\r\n\r\n")
    if b"101" not in head.split(b"\r\n")[0]:
        raise ConnectionError(f"WS handshake failed: {head[:120]!r}")
    return rest

def ws_encode(payload, opcode=0x2):
    b1 = 0x80 | opcode
    n = len(payload)
    hdr = bytes([b1])
    if n < 126:   hdr += bytes([0x80 | n])
    elif n < 65536: hdr += bytes([0x80 | 126]) + struct.pack("!H", n)
    else:           hdr += bytes([0x80 | 127]) + struct.pack("!Q", n)
    mask = os.urandom(4)
    hdr += mask
    masked = bytes(payload[i] ^ mask[i & 3] for i in range(n))
    return hdr + masked

class WsDecoder:
    def __init__(self): self.buf = bytearray()
    def feed(self, data):
        self.buf.extend(data)
        out = []
        while True:
            if len(self.buf) < 2: break
            b0, b1 = self.buf[0], self.buf[1]
            opcode = b0 & 0x0F
            masked = b1 & 0x80
            ln = b1 & 0x7F
            idx = 2
            if ln == 126:
                if len(self.buf) < 4: break
                ln = struct.unpack("!H", self.buf[2:4])[0]; idx = 4
            elif ln == 127:
                if len(self.buf) < 10: break
                ln = struct.unpack("!Q", self.buf[2:10])[0]; idx = 10
            if masked:
                if len(self.buf) < idx + 4: break
                mk = self.buf[idx:idx+4]; idx += 4
            else:
                mk = None
            if len(self.buf) < idx + ln: break
            payload = bytes(self.buf[idx:idx+ln])
            if mk:
                payload = bytes(payload[i] ^ mk[i & 3] for i in range(ln))
            del self.buf[:idx+ln]
            out.append((opcode, payload))
        return out

# ---------- session ----------
def handle(spk, addr):
    global _active
    peer = f"{addr[0]}:{addr[1]}"
    with _lock: _active += 1
    log("CONN", f"speaker connected from {peer} (active: {_active})")

    try:
        raw = socket.create_connection((MOMO_IP, MOMO_PORT), timeout=15)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
        try: ctx.set_ciphers("ALL:@SECLEVEL=0")
        except Exception: pass
        momo = ctx.wrap_socket(raw, server_hostname=WS_HOST)
        leftover = ws_handshake(momo)
        momo.settimeout(None)
        log("UP", f"WSS bridge OK for {peer}")
    except Exception as e:
        log("UP", f"FAILED upstream for {peer}: {e!r}")
        try: spk.close()
        except Exception: pass
        with _lock: _active -= 1
        return

    stop = threading.Event()
    spk_framer = MqttFramer()
    momo_framer = MqttFramer()
    ws_dec = WsDecoder()

    def spk_to_momo():
        try:
            while not stop.is_set():
                data = spk.recv(4096)
                if not data: return
                for fixed, body in spk_framer.feed(data):
                    on_mqtt_packet("spk->momo", fixed, body)
                try:
                    momo.sendall(ws_encode(data, opcode=0x2))
                except Exception:
                    return
        except (ConnectionAbortedError, ConnectionResetError, OSError):
            pass
        finally:
            stop.set()

    def momo_to_spk():
        try:
            if leftover:
                for op, pl in ws_dec.feed(leftover):
                    _on_ws(op, pl, momo, spk, momo_framer, stop)
                    if stop.is_set(): return
            while not stop.is_set():
                data = momo.recv(4096)
                if not data: return
                for op, pl in ws_dec.feed(data):
                    _on_ws(op, pl, momo, spk, momo_framer, stop)
                    if stop.is_set(): return
        except (ConnectionAbortedError, ConnectionResetError, TimeoutError, OSError):
            pass
        finally:
            stop.set()

    t1 = threading.Thread(target=spk_to_momo, daemon=True)
    t2 = threading.Thread(target=momo_to_spk, daemon=True)
    t1.start(); t2.start()
    stop.wait()
    for s in (spk, momo):
        try: s.close()
        except Exception: pass
    with _lock: _active -= 1
    log("CONN", f"session {peer} closed (active: {_active})")

def _on_ws(opcode, payload, momo, spk, framer, stop):
    if opcode == 0x8:
        stop.set(); return
    if opcode == 0x9:
        try: momo.sendall(ws_encode(payload, opcode=0xA))
        except Exception: stop.set()
        return
    if opcode == 0xA:
        return
    if payload:
        for fixed, body in framer.feed(payload):
            on_mqtt_packet("momo->spk", fixed, body)
        try:
            spk.sendall(payload)
        except Exception:
            stop.set()

def main():
    log("INIT", "=" * 54)
    log("INIT", "MoMo Speaker Relay (SBOX server)")
    log("INIT", f"  listen :{LISTEN_PORT}  ->  MoMo WSS {MOMO_IP}:{MOMO_PORT}{WS_PATH}")
    log("INIT", f"  webhook -> {SBOX_API}/api/webhooks/payment/momo")
    log("INIT", "=" * 54)
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((LISTEN_ADDR, LISTEN_PORT))
    s.listen(32)
    log("INIT", f"listening on {LISTEN_ADDR}:{LISTEN_PORT}")
    while True:
        raw, addr = s.accept()
        threading.Thread(target=handle, args=(raw, addr), daemon=True).start()

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        log("STOP", "shutting down")
