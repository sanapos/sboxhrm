#!/usr/bin/env python3
"""Sửa tệp docker compose của máy chủ SBOX cho an toàn cơ sở dữ liệu. Chạy lại nhiều lần không đổi thêm gì.

  patch_compose_db_safety.py <tệp vào> <tệp ra> [--no-stat-statements]

Chỉ đụng hai dịch vụ postgres và zktecoadms-api. KHÔNG đụng flutter-client: tệp web được chép thẳng vào container đó,
đổi cấu hình là Docker dựng lại container và mất web đang chạy.
"""
import re
import sys

MAX_CONNECTIONS, MAX_POOL, MIN_POOL = 400, 200, 20

PG_FLAGS = [
    # Truy vấn chậm hơn 1 giây ghi vào nhật ký container; không ghi giá trị tham số (tên, số điện thoại khách).
    ("log_min_duration_statement", "1000"),
    ("log_parameter_max_length", "0"),
    ("log_parameter_max_length_on_error", "0"),
    ("log_lock_waits", "on"),
    ("log_temp_files", "65536"),
    ("track_io_timing", "on"),
    ("shared_preload_libraries", "pg_stat_statements"),
]
LOGGING = ["logging:", "  driver: json-file", "  options:", '    max-size: "20m"', '    max-file: "5"']


def block(lines, header):
    """[đầu, cuối) của khối YAML có dòng tiêu đề `header` (đúng thụt lề)."""
    start = next((i for i, l in enumerate(lines) if l.rstrip() == header), None)
    if start is None:
        raise SystemExit(f"Không thấy «{header.strip()}» trong tệp compose")
    indent = len(header) - len(header.lstrip())
    end = start + 1
    while end < len(lines):
        l = lines[end]
        if l.strip() and not l.lstrip().startswith("#") and len(l) - len(l.lstrip()) <= indent:
            break
        end += 1
    while end > start + 1 and (not lines[end - 1].strip() or lines[end - 1].lstrip().startswith("#")):
        end -= 1  # dòng trống / chú thích phía dưới thuộc dịch vụ sau
    return start, end


def add_keys(lines, service, keys):
    """Thêm khóa còn thiếu ngay sau dòng restart: của dịch vụ."""
    start, end = block(lines, f"  {service}:")
    present = {m.group(1) for l in lines[start:end] if (m := re.match(r"    (\w+):", l))}
    at = next((i for i in range(start, end) if lines[i].startswith("    restart:")), end - 1) + 1
    new = []
    for key, body in keys:
        if key not in present:
            new += ["    " + b for b in body]
    lines[at:at] = new


def cap(text, pattern, limit):
    """Hạ số cố định vượt giới hạn; ${BIẾN:-số} thì để nguyên."""
    return re.sub(pattern + r"(\d+)", lambda m: m.group(1) + str(min(int(m.group(2)), limit)), text)


def patch(text, stat_statements=True):
    lines = text.replace("\r\n", "\n").split("\n")

    add_keys(lines, "postgres", [
        # Truy vấn song song dùng /dev/shm; Docker mặc định 64 MB, thiếu là lỗi «could not resize shared memory segment».
        ("shm_size", ["shm_size: 512mb"]),
        # Đủ thời gian ghi nốt dữ liệu khi khởi động lại (mặc định 10 giây rồi bị tắt ngang).
        ("stop_grace_period", ["stop_grace_period: 60s"]),
        ("logging", LOGGING),
    ])
    start, end = block(lines, "  postgres:")
    flags = [i for i in range(start, end) if re.match(r"\s+-c \w+=", lines[i])]
    if not flags:
        raise SystemExit("Dịch vụ postgres không có dòng «-c tham_số=giá_trị» — sửa tay theo docker-compose.*.yml")
    for i in flags:
        lines[i] = cap(lines[i], r"(max_connections=)", MAX_CONNECTIONS)
    have = {re.match(r"\s+-c (\w+)=", lines[i]).group(1) for i in flags}
    pad = re.match(r"\s+", lines[flags[-1]]).group(0)
    lines[flags[-1] + 1:flags[-1] + 1] = [
        f"{pad}-c {k}={v}" for k, v in PG_FLAGS
        if k not in have and (stat_statements or k != "shared_preload_libraries")]

    add_keys(lines, "zktecoadms-api", [("logging", LOGGING)])
    start, end = block(lines, "  zktecoadms-api:")
    out = []
    for l in lines[start:end]:
        if "DOTNET_ThreadPool_MinThreads" in l:
            continue  # .NET 8 không đọc biến này; số luồng nằm trong ZKTecoADMS.Api.csproj
        l = cap(l, r"(Maximum Pool Size=)", MAX_POOL)
        l = cap(l, r"(Minimum Pool Size=)", MIN_POOL)
        out.append(l)
    if not any("/app/backups" in l for l in out):
        at = next((i for i, l in enumerate(out) if ":/app/gc" in l), None)
        if at is None:
            raise SystemExit("Dịch vụ zktecoadms-api chưa gắn /opt/zkteco/gc — chạy scripts/_patch_server_ops_host.sh trước")
        pad = re.match(r"\s+", out[at]).group(0)
        out.insert(at + 1, f"{pad}- /opt/zkteco/backups:/app/backups:ro")
    lines[start:end] = out
    return "\n".join(lines)


if __name__ == "__main__":
    src, dst = sys.argv[1:3]
    with open(src, encoding="utf-8") as f:
        result = patch(f.read(), "--no-stat-statements" not in sys.argv)
    with open(dst, "w", encoding="utf-8", newline="\n") as f:
        f.write(result)
