#!/usr/bin/env python3
"""
Vá firmware ESP32-C2 loa MoMo: thay IP MQTT broker.

Dùng:
  python3 patch_esp32_momo_ip.py <firmware.bin> <new_ip> [output.bin]

Ví dụ:
  # Vá bản gốc (MoMo 58.84.1.84) sang server SBOX:
  python3 patch_esp32_momo_ip.py esp32c2_2M_20250909_all.bin 103.133.225.67 esp32c2_sboxpos.bin

  # Vá bản local (192.168.1.11) sang server SBOX:
  python3 patch_esp32_momo_ip.py esp32c2_mqtt_to_11.bin 103.133.225.67 esp32c2_sboxpos.bin

IP mới phải cùng độ dài hoặc ngắn hơn IP cũ (padding bằng null byte).
"""
import sys, os

KNOWN_IPS = [
    b"58.84.1.84",       # MoMo gốc
    b"192.168.1.11",     # bản vá local trước đó
]

def find_and_patch(data, new_ip_str):
    new_ip = new_ip_str.encode("ascii")
    patched = bytearray(data)
    total = 0

    for old_ip in KNOWN_IPS:
        offset = 0
        while True:
            pos = patched.find(old_ip, offset)
            if pos < 0:
                break
            # IP trong firmware thường kết thúc bằng null byte hoặc nằm trong chuỗi AT
            # Kiểm tra ký tự trước và sau không phải chữ số (tránh patch nhầm)
            before_ok = pos == 0 or patched[pos - 1] < ord('0') or patched[pos - 1] > ord('9')
            end = pos + len(old_ip)
            after_ok = end >= len(patched) or patched[end] < ord('0') or patched[end] > ord('9')

            if before_ok and after_ok:
                if len(new_ip) <= len(old_ip):
                    replacement = new_ip + b'\x00' * (len(old_ip) - len(new_ip))
                else:
                    print(f"WARNING: new IP '{new_ip_str}' longer than old '{old_ip.decode()}' at 0x{pos:X} — SKIPPED")
                    offset = end
                    continue
                patched[pos:pos + len(old_ip)] = replacement
                print(f"  patched 0x{pos:06X}: {old_ip.decode()!r} -> {new_ip_str!r}")
                total += 1
            offset = end

    return bytes(patched), total

def main():
    if len(sys.argv) < 3:
        print(__doc__)
        sys.exit(1)

    fw_path = sys.argv[1]
    new_ip  = sys.argv[2]
    out_path = sys.argv[3] if len(sys.argv) > 3 else fw_path.replace(".bin", f"_to_{new_ip.replace('.','_')}.bin")

    with open(fw_path, "rb") as f:
        data = f.read()

    print(f"Firmware: {fw_path} ({len(data)} bytes)")
    print(f"New IP: {new_ip}")

    patched, count = find_and_patch(data, new_ip)

    if count == 0:
        print("No known IP found in firmware!")
        sys.exit(1)

    with open(out_path, "wb") as f:
        f.write(patched)

    print(f"\nPatched {count} occurrence(s) -> {out_path}")

if __name__ == "__main__":
    main()
