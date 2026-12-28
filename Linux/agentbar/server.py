"""Authenticated dashboard and session-bound provider sign-in endpoints."""
from __future__ import annotations

import hashlib
import hmac
import json
import secrets
import sqlite3
import ssl
import time
from http.cookies import SimpleCookie, CookieError
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from .credentials import LoginError
from .holidays import HolidayStore
from .models import PROVIDERS
from .oauth import token_account
from .providers import ProviderError


RANGES = {"hour": 3600, "halfDay": 43200, "day": 86400, "week": 604800, "month": 2592000, "all": None}
SESSION_COOKIE_MAX_AGE = 400 * 86400
ASSETS = {"/": ("index.html", "text/html; charset=utf-8"),
          "/app.js": ("app.js", "text/javascript; charset=utf-8"),
          "/quota-display.js": ("quota-display.js", "text/javascript; charset=utf-8"),
          "/style.css": ("style.css", "text/css; charset=utf-8")}
ASSETS.update({"/provider-logos/" + provider + ".svg": ("provider-logos/" + provider + ".svg", "image/svg+xml")
               for provider in ("codex", "githubCopilot", "gemini", "claude", "zai", "junie")})


def valid_account_key(key):
    return isinstance(key, str) and len(key) == 64 and all(c in "0123456789abcdef" for c in key)


def access_key(path):
    path = Path(path)
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with path.open("x") as stream:
            path.chmod(0o600)
            stream.write(secrets.token_urlsafe(32) + "\n")
    value = path.read_text().strip()
    if len(value) < 24:
        raise ValueError("Web access key must contain at least 24 characters")
    path.chmod(0o600)
    return value


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, collector, key):
        super().__init__(address, Handler)
        self.collector = collector
        self.holidays = HolidayStore(collector.store.path.parent / "holidays") if collector else None
        self.key = key
        self.failed_logins = {}
        import threading
        self.login_lock = threading.Lock()

    def session(self):
        payload = "v1." + secrets.token_hex(32)
        signature = hmac.new(self.key.encode(), payload.encode(), hashlib.sha256).hexdigest()
        return payload + "." + signature

    def valid_session(self, value):
        try:
            if value.startswith("v1."):
                payload, signature = value.rsplit(".", 1)
                nonce = payload[3:]
                if len(nonce) != 64 or any(c not in "0123456789abcdef" for c in nonce):
                    return False
                expected = hmac.new(self.key.encode(), payload.encode(), hashlib.sha256).hexdigest()
                return hmac.compare_digest(expected, signature)
            # 旧版尚未过期的 12 小时会话在下次请求时自动升级。
            expires, signature = value.split(".", 1)
            expected = hmac.new(self.key.encode(), expires.encode(), hashlib.sha256).hexdigest()
            now = time.time()
            return now < int(expires) <= now + 12 * 3600 and hmac.compare_digest(expected, signature)
        except (ValueError, TypeError, AttributeError):
            return False


class Handler(BaseHTTPRequestHandler):
    server_version = "AgentBar"

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def log_message(self, format, *args):
        # URL、cookie 和请求体都可能包含访问密钥，访问日志不记录这些内容。
        pass

    def respond(self, status, data, content_type="application/json; charset=utf-8", cookie=None):
        # 浏览器限制持久 Cookie 的最长寿命，每次已登录的访问都重新续期。
        if cookie is None and getattr(self, "_session", None):
            cookie = self.cookie(self._session)
        body = json.dumps(data).encode() if content_type.startswith("application/json") else data
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        self.wfile.write(body)

    def authorized(self):
        self._session = None
        bearer = self.headers.get("Authorization", "")
        if bearer.startswith("Bearer ") and hmac.compare_digest(bearer[7:].encode(), self.server.key.encode()):
            return True
        try:
            cookies = SimpleCookie(self.headers.get("Cookie", ""))
            value = cookies.get("agentbar_session")
            if value and self.server.valid_session(value.value):
                self._session = value.value if value.value.startswith("v1.") else self.server.session()
                return True
            return False
        except CookieError:
            return False

    def cookie(self, session):
        secure = "; Secure" if isinstance(self.connection, ssl.SSLSocket) else ""
        return "agentbar_session=%s; Path=/; HttpOnly; SameSite=Strict; Max-Age=%s%s" % (
            session, SESSION_COOKIE_MAX_AGE if session else 0, secure)

    def do_GET(self):
        path = urlsplit(self.path)
        if path.path in ASSETS:
            filename, mime = ASSETS[path.path]
            self.respond(200, (Path(__file__).parent / "static" / filename).read_bytes(), mime)
            return
        if not self.authorized():
            self.respond(401, {"error": "Enter the server's Web access key to continue."})
            return
        try:
            if path.path == "/api/state":
                self.respond(200, self.server.collector.state())
            elif path.path == "/api/available-accounts":
                self.respond(200, self.server.collector.available_accounts())
            elif path.path == "/api/holidays/countries":
                self.respond(200, self.server.holidays.countries())
            elif path.path == "/api/holidays":
                params = parse_qs(path.query)
                try:
                    result = self.server.holidays.calendar(params["country"][0], int(params["year"][0]))
                except (KeyError, ValueError):
                    self.respond(400, {"error": "Invalid holiday country or year"})
                    return
                self.respond(200, result)
            elif path.path == "/api/history/accounts":
                self.respond(200, self.server.collector.history_accounts())
            elif path.path in ("/api/history", "/api/history/summary"):
                params = parse_qs(path.query)
                key = params.get("account", [""])[0]
                range_name = params.get("range", ["day"])[0]
                if not valid_account_key(key) or range_name not in RANGES:
                    self.respond(400, {"error": "Invalid account or history range"})
                    return
                collector = self.server.collector
                if path.path == "/api/history/summary":
                    self.respond(200, collector.history.account_counts(key))
                else:
                    self.respond(200, collector.history.query(key, RANGES[range_name],
                                                             configured=collector.store.is_active(key)))
            else:
                self.respond(404, {"error": "Not found"})
        except Exception:
            self.respond(500, {"error": "Could not read history; check server storage."})

    def provider_login(self, path, body):
        collector = self.server.collector
        logins = collector.logins
        owner = self._session or "bearer"
        provider = body.get("provider")
        expected_key = body.get("accountKey")
        if path in ("/api/login/start", "/api/login/token"):
            if not isinstance(provider, str) or provider not in PROVIDERS:
                raise LoginError("请选择有效的服务。")
            if expected_key is not None:
                account = collector.store.accounts().get(expected_key) if isinstance(expected_key, str) else None
                if not account or not account.enabled or account.provider != provider:
                    raise LoginError("请重新选择需要授权的账户。")
            if path == "/api/login/token":
                credential = token_account(provider, body.get("token"))
                return {"key": collector.sign_in(credential, expected_key)}
            return logins.start(owner, provider, body.get("method"), expected_key)
        login_id = body.get("loginId")
        if not isinstance(login_id, str) or not login_id:
            raise LoginError("请选择有效的登录请求。")
        if path == "/api/login/cancel":
            logins.cancel(owner, login_id)
            return {"ok": True}
        attempt, credential = logins.complete(owner, login_id, body.get("callback"))
        if credential is None:
            return {"pending": True, "interval": attempt.interval}
        return {"key": collector.sign_in(credential, attempt.expected_key)}

    def do_POST(self):
        origin = self.headers.get("Origin")
        if origin and urlsplit(origin).netloc != self.headers.get("Host"):
            self.respond(403, {"error": "Cross-origin requests are not allowed"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 16384 or self.headers.get_content_type() != "application/json":
                raise ValueError()
            body = json.loads(self.rfile.read(length))
            if not isinstance(body, dict):
                raise ValueError()
        except (ValueError, OSError):
            self.respond(400, {"error": "Expected a small JSON object"})
            return
        path = urlsplit(self.path).path
        if path == "/api/session":
            address = self.client_address[0]
            with self.server.login_lock:
                now = time.time()
                self.server.failed_logins = {ip: value for ip, value in self.server.failed_logins.items() if value[1] > now - 300}
                count, last = self.server.failed_logins.get(address, (0, now))
                if count >= 10:
                    self.respond(429, {"error": "Too many attempts. Try again in five minutes."})
                    return
                key = body.get("key")
                if not isinstance(key, str) or not hmac.compare_digest(key.encode(), self.server.key.encode()):
                    self.server.failed_logins[address] = (count + 1, last)
                    self.respond(401, {"error": "Incorrect Web access key"})
                    return
                self.server.failed_logins.pop(address, None)
            self.respond(200, {"ok": True}, cookie=self.cookie(self.server.session()))
        elif not self.authorized():
            self.respond(401, {"error": "Enter the Web access key to continue."})
        elif path == "/api/logout":
            self.server.collector.logins.cancel(self._session or "bearer")
            self.respond(200, {"ok": True}, cookie=self.cookie(""))
        elif path in ("/api/login/start", "/api/login/complete", "/api/login/cancel", "/api/login/token"):
            try:
                result = self.provider_login(path, body)
            except LoginError as error:
                self.respond(400, {"error": str(error)})
            except ProviderError as error:
                reason = "HTTP %s" % error.status if error.status else "连接失败"
                self.respond(502, {"error": "授权服务暂时不可用（%s），请重新登录。" % reason})
            except OSError:
                self.respond(500, {"error": "无法保存账户，请检查服务器存储权限。"})
            except (AttributeError, KeyError, TypeError, ValueError, OverflowError):
                self.respond(502, {"error": "授权响应无效，请重新登录。"})
            else:
                self.respond(200, result)
        elif path == "/api/refresh":
            self.server.collector.request_refresh()
            self.respond(202, {"ok": True})
        elif path == "/api/history/delete":
            key = body.get("key")
            if not valid_account_key(key):
                self.respond(400, {"error": "无效的账户标识。"})
                return
            try:
                counts = self.server.collector.delete_account_history(key)
            except (sqlite3.Error, OSError):
                self.respond(500, {"error": "无法删除用量历史，请检查服务器存储后重试。"})
            else:
                self.respond(200, counts)
        elif path == "/api/accounts":
            key, enabled = body.get("key"), body.get("enabled")
            if not valid_account_key(key) or not isinstance(enabled, bool):
                self.respond(400, {"error": "Expected an account key and enabled boolean"})
                return
            try:
                self.server.collector.set_account(key, enabled)
                self.respond(200, {"ok": True})
            except LoginError as error:
                self.respond(400, {"error": str(error)})
            except OSError:
                self.respond(500, {"error": "Could not save account selection"})
        else:
            self.respond(404, {"error": "Not found"})
