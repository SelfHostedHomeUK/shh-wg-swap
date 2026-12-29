#!/usr/bin/env python3
"""SHH WG Swap - web page for wgswap. Standard library only.

Runs as an ordinary user. Everything that needs root goes through
`sudo wgswap`, which does its own checking.
"""
import getpass, hashlib, hmac, ipaddress, json, os, re, secrets, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from http.cookies import SimpleCookie

CONFIG = "/etc/wgswap-web.json"
STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")
WGSWAP = ["sudo", "-n", "/usr/local/sbin/wgswap"]
SESSION_DAYS = 30
TYPES = {"html": "text/html; charset=utf-8", "css": "text/css", "js": "text/javascript",
         "svg": "image/svg+xml", "webp": "image/webp"}
PUBLIC = {"/style.css", "/app.js", "/shield.webp", "/banner.webp", "/icon.svg"}
NAME = re.compile(r"[a-z][a-z0-9-]{0,14}")
NAME_HELP = "Tunnel names are up to 15 lowercase letters, numbers and dashes, starting with a letter"


def hash_pw(password, salt):
    return hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt), n=2**14, r=8, p=1).hex()


def set_password():
    with open(CONFIG) as f:
        cfg = json.load(f)
    while True:
        pw = getpass.getpass("Choose a password for the web page (8 or more characters): ")
        if len(pw) < 8:
            print("Too short.")
        elif pw != getpass.getpass("Same again: "):
            print("They didn't match.")
        else:
            break
    cfg["salt"] = secrets.token_hex(16)
    cfg["hash"] = hash_pw(pw, cfg["salt"])
    with open(CONFIG, "w") as f:
        json.dump(cfg, f, indent=2)


def wgswap(*args, stdin="", timeout=300):
    try:
        p = subprocess.run(WGSWAP + list(args), input=stdin, capture_output=True, text=True, timeout=timeout)
        return p.returncode == 0, (p.stdout + p.stderr).strip()
    except subprocess.TimeoutExpired:
        return False, "That took too long"


class State:
    """Status for the page, cached briefly so several open tabs don't pile up."""

    def __init__(self):
        self.lock = threading.Lock()
        self.data, self.at = None, 0
        self.where, self.where_key, self.where_at = None, None, 0
        self.job, self.job_lock = None, threading.Lock()

    def get(self):
        with self.lock:
            if self.data is None or time.time() - self.at > 4:
                at, out = time.time(), {}
                for key, args in (("status", ("status", "--json")), ("tunnels", ("list", "--json"))):
                    text = wgswap(*args, timeout=30)[1]
                    try:
                        out[key] = json.loads(text)
                    except ValueError:
                        out[key], out["error"] = None, text or "wgswap gave no answer"
                out["events"] = wgswap("events", timeout=10)[1].splitlines()[::-1]
                self.data, self.at = out, at
                self.check_where(out)
            return dict(self.data, job=self.job, where=self.where, devices=CFG.get("devices", "your devices"))

    def check_where(self, out):
        st = out["status"] or {}
        up = next((t for t in out["tunnels"] or [] if t["up"]), None)
        key = (up["name"], up["server"]) if up and st.get("traffic") else None
        if key != self.where_key:
            self.where, self.where_key, self.where_at = None, key, 0
        if key and time.time() - self.where_at > 900:
            self.where_at = time.time()
            threading.Thread(target=self.fetch_where, args=(key,), daemon=True).start()

    def fetch_where(self, key):
        try:
            d = json.loads(wgswap("where", timeout=20)[1])
            where = {k: str(d.get(k) or "") for k in ("country", "city", "mullvad_exit_ip_hostname")}
        except (ValueError, AttributeError):
            self.where_at = time.time() - 840     # have another go in a minute
            return
        if key == self.where_key:
            self.where = where

    def start(self, label, *args, stdin=""):
        with self.job_lock:
            if self.job and self.job["running"]:
                return False
            job = self.job = {"id": secrets.token_hex(4), "label": label, "running": True, "ok": None, "text": ""}

        def work():
            try:
                ok, text = wgswap(*args, stdin=stdin)
            except Exception as e:
                ok, text = False, str(e)
            with self.lock:
                self.data = None
                self.job = dict(job, running=False, ok=ok, text=text)
        threading.Thread(target=work, daemon=True).start()
        return True


STATE = State()
SESSIONS = {}
FAILS = {}


class Handler(BaseHTTPRequestHandler):
    server_version, sys_version = "shh-wg-swap", ""
    protocol_version = "HTTP/1.1"
    timeout = 30

    def log_message(self, *a):
        pass

    def reply(self, code, body=b"", ctype="application/json", cookie=None):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(code)
        for k, v in (("Content-Type", ctype), ("Content-Length", str(len(body))),
                     ("Cache-Control", "no-store" if ctype == "application/json" else "no-cache"),
                     ("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "DENY"),
                     ("Referrer-Policy", "no-referrer"),
                     ("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")):
            self.send_header(k, v)
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        self.wfile.write(body)

    def allowed(self):
        ip = ipaddress.ip_address(self.client_address[0])
        if ip.is_loopback or any(ip in n for n in NETS):
            return True
        self.close_connection = True
        self.reply(403, {"error": "Local network only"})
        return False

    def session(self):
        try:
            token = SimpleCookie(self.headers.get("Cookie", ""))["shh"].value
        except Exception:
            return None
        return token if SESSIONS.get(token, 0) > time.time() else None

    def do_GET(self):
        if not self.allowed():
            return
        path = self.path.split("?")[0]
        if path == "/api/state":
            return self.reply(200, STATE.get()) if self.session() else self.reply(401, {"error": "Signed out"})
        if path == "/":
            path = "/index.html" if self.session() else "/login.html"
        elif path not in PUBLIC:
            return self.reply(404, {"error": "Not found"})
        with open(STATIC + path, "rb") as f:
            self.reply(200, f.read(), TYPES[path.rsplit(".", 1)[1]])

    def do_POST(self):
        if not self.allowed():
            return
        try:
            size = int(self.headers.get("Content-Length", 0))
        except ValueError:
            size = -1
        # another website can't add this header without permission, so it can't press our buttons
        if not 0 <= size <= 65536 or self.headers.get("X-SHH") != "1":
            self.close_connection = True
            return self.reply(400, {"error": "Bad request"})
        try:
            body = json.loads(self.rfile.read(size) or b"{}")
        except ValueError:
            body = None
        if not isinstance(body, dict):
            return self.reply(400, {"error": "Bad request"})
        if self.path == "/api/login":
            return self.login(str(body.get("password", "")))
        token = self.session()
        if not token:
            return self.reply(401, {"error": "Signed out"})
        if self.path == "/api/logout":
            SESSIONS.pop(token, None)
            return self.reply(200, {}, cookie="shh=; Path=/; Max-Age=0")

        name = str(body.get("name", ""))
        if self.path in ("/api/switch", "/api/import", "/api/remove") and not NAME.fullmatch(name):
            return self.reply(400, {"error": NAME_HELP})
        jobs = {
            "/api/switch": ("Switching to " + name, "switch", name),
            "/api/remove": ("Removing " + name, "remove", name),
            "/api/refresh": ("Refreshing the tunnel, about two minutes", "refresh"),
            "/api/off": ("Turning the VPN off", "off"),
            "/api/on": ("Turning the VPN on", "on"),
        }
        if self.path == "/api/test":
            if body.get("all") is True:
                started = STATE.start("Testing the spare tunnels", "test", "--all")
            elif NAME.fullmatch(name):
                started = STATE.start("Testing " + name, "test", name)
            else:
                return self.reply(400, {"error": NAME_HELP})
        elif self.path == "/api/import":
            conf, test = str(body.get("conf", "")), body.get("test") is not False
            if not conf.strip():
                return self.reply(400, {"error": "Choose a file or paste a conf first"})
            source = re.sub(r"[^A-Za-z0-9 ._-]", "", str(body.get("filename", "")))[:60]
            args = ["import", name, "--source=" + source] + ([] if test else ["--no-test"])
            started = STATE.start(("Testing and saving " if test else "Saving ") + name, *args, stdin=conf)
        elif self.path in jobs:
            started = STATE.start(*jobs[self.path])
        else:
            return self.reply(404, {"error": "Not found"})
        if not started:
            return self.reply(409, {"error": "Still busy with the last thing, give it a moment"})
        self.reply(202, {"job": STATE.job["id"]})

    def login(self, password):
        ip, now = self.client_address[0], time.time()
        n, until = FAILS.get(ip, (0, 0))
        if until > now:
            return self.reply(429, {"error": "Too many tries. Wait %d seconds." % (until - now + 1)})
        if not hmac.compare_digest(hash_pw(password, CFG["salt"]), CFG["hash"]):
            FAILS[ip] = (n + 1, now + 60 if n >= 4 else 0)
            return self.reply(403, {"error": "That's not the password"})
        FAILS.pop(ip, None)
        for t in [t for t, exp in list(SESSIONS.items()) if exp < now]:
            SESSIONS.pop(t, None)
        token = secrets.token_urlsafe(32)
        SESSIONS[token] = now + SESSION_DAYS * 86400
        self.reply(200, {}, cookie="shh=%s; Path=/; HttpOnly; SameSite=Strict; Max-Age=%d" % (token, SESSION_DAYS * 86400))


if __name__ == "__main__":
    if "--set-password" in sys.argv:
        set_password()
        sys.exit()
    with open(CONFIG) as f:
        CFG = json.load(f)
    NETS = [ipaddress.ip_network(n, strict=False) for n in CFG["allow"]]
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer(("0.0.0.0", int(CFG.get("port", 8090))), Handler).serve_forever()
