"""Do thu mot may Hikvision xem co dung duoc phuong an A (HTTP listening) khong.

Chay tu may tinh CUNG MANG LAN voi may cham cong:

    python scripts/hik-probe.py 192.168.1.64 admin "matkhau"

Khong can thu vien ngoai. Script chi DOC, khong doi cau hinh gi tren may,
tru khi them --set-url <url> (luc do moi ghi httpHosts).
"""
import argparse
import json
import sys
import urllib.error
import urllib.request
from datetime import datetime, timedelta


def client(host, user, pwd):
    base = f"http://{host}"
    mgr = urllib.request.HTTPPasswordMgrWithDefaultRealm()
    mgr.add_password(None, base, user, pwd)
    opener = urllib.request.build_opener(
        urllib.request.HTTPDigestAuthHandler(mgr),
        urllib.request.HTTPBasicAuthHandler(mgr),
    )
    return base, opener


def call(base, opener, method, path, body=None, ctype=None):
    req = urllib.request.Request(base + path, method=method)
    if body is not None:
        data = body if isinstance(body, bytes) else body.encode("utf-8")
        req.data = data
        req.add_header("Content-Type", ctype or "application/json")
    try:
        with opener.open(req, timeout=15) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except Exception as e:  # mang khong thong, may tat...
        return 0, f"{type(e).__name__}: {e}"


def show(title, status, text, limit=900):
    print(f"\n--- {title}")
    print(f"HTTP {status}")
    t = text.strip()
    print(t[:limit] + ("..." if len(t) > limit else ""))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("host", help="IP may cham cong trong LAN, co the kem :port")
    ap.add_argument("user", help="tai khoan admin cua may")
    ap.add_argument("pwd", help="mat khau may")
    ap.add_argument("--set-url", help="neu dat: ghi httpHosts tro vao URL nay (vi du https://sboxhrm.com/hik/event/<token>)")
    a = ap.parse_args()

    base, opener = client(a.host, a.user, a.pwd)
    print(f"Do thu may {base} ...")

    st, tx = call(base, opener, "GET", "/ISAPI/System/deviceInfo?format=json")
    show("1. Thong tin may (model + firmware)", st, tx)
    if st == 0:
        sys.exit("Khong noi duoc toi may. Kiem IP, cap mang, tuong lua.")

    st, tx = call(base, opener, "GET", "/ISAPI/Event/notification/httpHosts/capabilities?format=json")
    show("2. May co ho tro HTTP listening khong (cai phuong an A can)", st, tx, 1600)
    has_http_listening = st == 200
    json_ok = "json" in tx.lower()

    st, tx = call(base, opener, "GET", "/ISAPI/Event/notification/httpHosts?format=json")
    show("3. Dang tro vao URL nao (httpHosts hien tai)", st, tx, 1600)

    end = datetime.now()
    begin = end - timedelta(days=1)
    q = {
        "AcsEventCond": {
            "searchID": "sbox-probe",
            "searchResultPosition": 0,
            "maxResults": 2,
            "major": 0,
            "minor": 0,
            "startTime": begin.strftime("%Y-%m-%dT%H:%M:%S+07:00"),
            "endTime": end.strftime("%Y-%m-%dT%H:%M:%S+07:00"),
        }
    }
    st, tx = call(base, opener, "POST", "/ISAPI/AccessControl/AcsEvent?format=json", json.dumps(q))
    show("4. Doc lai luot cham da luu trong may (phuong an B)", st, tx, 1200)
    has_acsevent = st == 200

    for path in (
        "/ISAPI/System/Network/EHome?format=json",
        "/ISAPI/System/Network/ISUP?format=json",
        "/ISAPI/System/Network/ISUP/capabilities?format=json",
    ):
        st, tx = call(base, opener, "GET", path)
        if st != 404:
            show(f"5. ISUP/EHome ({path})", st, tx, 900)

    if a.set_url:
        print("\n--- 6. Ghi httpHosts (chi lam khi ban dua --set-url)")
        from urllib.parse import urlsplit
        u = urlsplit(a.set_url)
        xml = f"""<HttpHostNotificationList>
  <HttpHostNotification>
    <id>1</id>
    <url>{u.path}</url>
    <protocolType>{'HTTPS' if u.scheme == 'https' else 'HTTP'}</protocolType>
    <parameterFormatType>json</parameterFormatType>
    <addressingFormatType>hostname</addressingFormatType>
    <hostName>{u.hostname}</hostName>
    <portNo>{u.port or (443 if u.scheme == 'https' else 80)}</portNo>
    <httpAuthenticationMethod>none</httpAuthenticationMethod>
  </HttpHostNotification>
</HttpHostNotificationList>"""
        st, tx = call(base, opener, "PUT", "/ISAPI/Event/notification/httpHosts", xml, "application/xml")
        show("Ket qua ghi", st, tx)
        st, tx = call(base, opener, "POST", "/ISAPI/Event/notification/httpHosts/1/test", xml, "application/xml")
        show("May tu thu goi vao URL do", st, tx)

    print("\n=== KET LUAN ===")
    print(f"HTTP listening (phuong an A){'  CO' if has_http_listening else '  KHONG thay (buoc 2 khong tra 200)'}")
    print(f"Dinh dang JSON cho su kien     {'co trong danh sach' if (has_http_listening and json_ok) else 'chua thay -> co the may chi gui XML'}")
    print(f"Doc lai luot cham AcsEvent     {'CO (phuong an B chay duoc)' if has_acsevent else 'KHONG'}")


if __name__ == "__main__":
    main()
