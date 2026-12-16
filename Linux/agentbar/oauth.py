"""Browser authorization and renewal for AgentBar's background collector."""
import base64
import hashlib
import hmac
import re
import secrets
import shutil
import threading
import time
from dataclasses import dataclass, replace
from functools import lru_cache
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

from .credentials import Credential, LoginError, account_key, codex_credential, first_text, profile_credential, token_fields
from .models import PROVIDERS
from .providers import ProviderError, request_json


# 与桌面版共用公开客户端 ID。Google 的客户端元数据只在服务端从已安装的程序包加载。
CODEX_CLIENT = "app_EMoamEEZ73f0CkXaXp7hrann"
GITHUB_CLIENT = "Ov23liV9UpD7Rnfnskm3"
CLAUDE_CLIENT = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
CODEX_DEVICE = "https://auth.openai.com/api/accounts/deviceauth/"
TOKEN_URLS = {
    "codex": "https://auth.openai.com/oauth/token",
    "gemini": "https://oauth2.googleapis.com/token",
    "claude": "https://platform.claude.com/v1/oauth/token",
}
CALLBACKS = {
    "codex": "http://localhost:1457/auth/callback",
    "gemini": "http://127.0.0.1:1458/oauth2callback",
    "claude": "http://localhost:54546/callback",
}


def token_account(provider, value):
    if provider not in ("zai", "junie") or not isinstance(value, str):
        raise LoginError("请选择需要使用令牌的服务。")
    token = value.strip()
    if token.lower().startswith("bearer "):
        token = token[7:].strip()
    if not token or not token.isascii() or not token.isprintable() or " " in token:
        raise LoginError("请输入有效的令牌。")
    return Credential(account_key(provider, token), provider, PROVIDERS[provider], token)


@lru_cache(maxsize=1)
def gemini_client():
    home = Path.home()
    paths = [shutil.which("gemini"), home / ".local/bin/gemini", "/usr/local/bin/gemini"]
    paths.extend(sorted((home / ".nvm/versions/node").glob("*/bin/gemini"), reverse=True))
    for path in paths:
        if not path or not Path(path).is_file():
            continue
        program = Path(path).resolve()
        root = program.parent.parent
        sources = [root / "node_modules/@google/gemini-cli-core/dist/src/code_assist/oauth2.js",
                   root.parent / "gemini-cli-core/dist/src/code_assist/oauth2.js"]
        sources.extend(sorted((root / "bundle").glob("*.js")))
        for source in sources:
            try:
                data = source.read_text()
            except (OSError, UnicodeError):
                continue
            client_id = re.search(r"""\bOAUTH_CLIENT_ID\s*=\s*['"]([^'"]+)['"]""", data)
            secret = re.search(r"""\bOAUTH_CLIENT_SECRET\s*=\s*['"]([^'"]+)['"]""", data)
            if client_id and secret:
                return {"client_id": client_id[1], "client_secret": secret[1]}
    raise LoginError("找不到 Gemini 的 OAuth 客户端配置。请在服务器安装或更新 Gemini CLI 后重试。")


def client_fields(provider):
    if provider == "gemini":
        return gemini_client()
    return {"client_id": CODEX_CLIENT if provider == "codex" else CLAUDE_CLIENT}


def authorize_url(attempt):
    challenge = hashlib.sha256(attempt.verifier.encode()).digest()
    params = dict(response_type="code", state=attempt.state, redirect_uri=CALLBACKS[attempt.provider],
                  client_id=client_fields(attempt.provider)["client_id"], code_challenge_method="S256",
                  code_challenge=base64.urlsafe_b64encode(challenge).decode().rstrip("="))
    if attempt.provider == "codex":
        url = "https://auth.openai.com/oauth/authorize"
        params.update(scope="openid profile email offline_access api.connectors.read api.connectors.invoke",
                      prompt="login consent", originator="agentbar", id_token_add_organizations="true",
                      codex_cli_simplified_flow="true")
    elif attempt.provider == "gemini":
        url = "https://accounts.google.com/o/oauth2/v2/auth"
        params.update(scope=" ".join("https://www.googleapis.com/auth/" + scope for scope in
                                     ("cloud-platform", "userinfo.email", "userinfo.profile")),
                      prompt="select_account consent", access_type="offline", include_granted_scopes="true")
    else:
        url = "https://platform.claude.com/oauth/authorize"
        params.update(scope="user:profile user:inference")
    return url + "?" + urlencode(params)


@dataclass(repr=False)
class LoginAttempt:
    owner: str
    provider: str
    expected_key: str
    expires: float
    state: str = ""
    verifier: str = ""
    device_id: str = ""
    user_code: str = ""
    interval: int = 0
    next_poll: float = 0
    busy: bool = False

    def callback_code(self, callback):
        if not isinstance(callback, str):
            raise LoginError("请粘贴登录完成后地址栏中的完整网址。")
        try:
            url = urlsplit(callback.strip())
            params = parse_qs(url.query, keep_blank_values=True, max_num_fields=32)
        except ValueError:
            raise LoginError("回调网址格式有误，请重新复制完整网址。") from None
        states, codes = params.get("state", []), params.get("code", [])
        if (url._replace(query="").geturl() != CALLBACKS[self.provider] or len(states) != 1 or
                not hmac.compare_digest(states[0].encode(), self.state.encode())):
            raise LoginError("回调网址与本次登录不匹配，请从刚才打开的登录页复制完整网址。")
        if "error" in params:
            raise LoginError("授权已取消，请返回重新登录。")
        if len(codes) != 1 or not codes[0].strip():
            raise LoginError("回调网址缺少授权码，请重新复制。")
        return codes[0]


class BrowserLogins:
    def __init__(self, request=request_json):
        self.request = request
        self.pending = {}
        self.lock = threading.Lock()

    def start(self, owner, provider, method=None, expected_key=None):
        now = time.monotonic()
        attempt = LoginAttempt(owner, provider, expected_key, now + 900)
        if not method:
            method = "device" if provider in ("codex", "githubCopilot") else "browser"
        if method == "device" and provider in ("codex", "githubCopilot"):
            if provider == "codex":
                device = self.request(CODEX_DEVICE + "usercode", body={"client_id": CODEX_CLIENT})
                attempt.device_id = first_text(device, "device_auth_id")
                url = "https://auth.openai.com/codex/device"
            else:
                device = self.request("https://github.com/login/device/code", form=True,
                                      body={"client_id": GITHUB_CLIENT, "scope": "read:user"})
                attempt.device_id = first_text(device, "device_code")
                url = "https://github.com/login/device"
            attempt.user_code = first_text(device, "user_code", "usercode")
            if not attempt.device_id or not attempt.user_code:
                raise LoginError("未能取得设备码，请重新登录。")
            attempt.interval = max(1, int(device.get("interval") or 5))
            attempt.next_poll = time.monotonic() + attempt.interval
            attempt.expires = now + min(900, int(device.get("expires_in") or 900))
            result = dict(authorizationUrl=url, userCode=attempt.user_code, interval=attempt.interval)
        elif method == "browser" and provider in CALLBACKS:
            attempt.state = secrets.token_urlsafe(32)
            attempt.verifier = secrets.token_urlsafe(64)
            result = dict(authorizationUrl=authorize_url(attempt), callbackUrl=CALLBACKS[provider])
        else:
            raise LoginError("此服务不支持所选登录方式。")
        login_id = secrets.token_urlsafe(32)
        with self.lock:
            self.pending = {key: flow for key, flow in self.pending.items() if flow.expires > now}
            if len(self.pending) >= 32:
                raise LoginError("等待授权的请求过多，请稍后重试。")
            self.pending[login_id] = attempt
        return dict(result, loginId=login_id)

    def cancel(self, owner, login_id=None):
        with self.lock:
            self.pending = {key: flow for key, flow in self.pending.items()
                            if flow.owner != owner or (login_id is not None and key != login_id)}

    def complete(self, owner, login_id, callback=None):
        # 绑定发起登录的 Web 会话。网络请求在锁外执行，允许其他账户同时登录或取消。
        with self.lock:
            attempt = self.pending.get(login_id)
            if not attempt or attempt.owner != owner or attempt.expires <= time.monotonic():
                raise LoginError("登录请求已过期或已结束，请重新登录。")
            if attempt.busy or time.monotonic() < attempt.next_poll:
                return attempt, None
            code = None if attempt.device_id else attempt.callback_code(callback)
            attempt.busy = True
        try:
            if attempt.device_id:
                credential = self._poll_device(attempt)
            else:
                credential = self._exchange(attempt, code, attempt.verifier, CALLBACKS[attempt.provider])
        except Exception:
            self.cancel(owner, login_id)
            raise
        with self.lock:
            if self.pending.get(login_id) is not attempt or attempt.expires <= time.monotonic():
                raise LoginError("登录请求已取消或已过期。")
            if credential is None:
                attempt.busy = False
                attempt.next_poll = time.monotonic() + attempt.interval
                return attempt, None
            del self.pending[login_id]
            return attempt, credential

    def _poll_device(self, attempt):
        if attempt.provider == "codex":
            try:
                result = self.request(CODEX_DEVICE + "token", body={
                    "device_auth_id": attempt.device_id, "user_code": attempt.user_code})
            except ProviderError as error:
                if error.status in (403, 404):
                    return None
                raise
            return self._exchange(attempt, result["authorization_code"], result["code_verifier"],
                                  "https://auth.openai.com/deviceauth/callback")

        tokens = self.request("https://github.com/login/oauth/access_token", form=True, body={
            "client_id": GITHUB_CLIENT, "device_code": attempt.device_id,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code"})
        if tokens.get("error") == "slow_down":
            attempt.interval += 5
            return None
        if tokens.get("error") == "authorization_pending":
            return None
        if not tokens.get("access_token"):
            raise LoginError("GitHub 授权已取消或设备码已失效，请重新登录。")
        profile = self.request("https://api.github.com/user", tokens["access_token"])
        return profile_credential(attempt.provider, tokens, profile)

    def _exchange(self, attempt, code, verifier, redirect_uri):
        provider = attempt.provider
        body = dict(client_fields(provider), grant_type="authorization_code", code=code,
                    redirect_uri=redirect_uri, code_verifier=verifier)
        if provider == "claude":
            body["state"] = attempt.state
        tokens = self.request(TOKEN_URLS[provider], body=body, form=provider != "claude")
        if provider == "codex":
            return codex_credential(tokens)
        access = token_fields(tokens)["token"]
        if provider == "gemini":
            profile = self.request("https://www.googleapis.com/oauth2/v2/userinfo", access)
        else:
            profile = self.request("https://api.anthropic.com/api/oauth/profile", access,
                                   headers={"anthropic-beta": "oauth-2025-04-20"})
        return profile_credential(provider, tokens, profile)

    def refresh(self, account):
        provider = account.provider
        body = dict(client_fields(provider), grant_type="refresh_token", refresh_token=account.refresh_token)
        try:
            tokens = self.request(TOKEN_URLS[provider], body=body, form=provider != "claude")
        except ProviderError as error:
            if error.status in (400, 401, 403):
                raise LoginError("登录已失效，请重新授权以继续采样。") from None
            raise
        if provider == "codex":
            return codex_credential(tokens, previous=account)
        return replace(account, **token_fields(tokens, previous=account))
