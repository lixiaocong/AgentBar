"""Private, atomic storage for browser logins, independent of quota history."""
import json
import os
import re
import tempfile
import threading
from dataclasses import asdict, replace
from pathlib import Path

from .credentials import Credential, LoginError, account_key
from .models import PROVIDERS


class AccountStore:
    def __init__(self, directory):
        self.path = Path(directory) / "credentials.json"
        self.lock = threading.Lock()
        self._accounts = {}
        legacy = self.path.with_name("accounts.json")
        if self.path.exists():
            self.path.chmod(0o600)
            rows = [Credential(**entry) for entry in json.loads(self.path.read_text())]
        elif legacy.exists():
            # 旧版启用名单只提供显示信息，首次授权前暂停该账户的采样。
            rows = [Credential(key, meta["provider"], meta["label"])
                    for key, meta in json.loads(legacy.read_text()).items()]
        else:
            rows = []
        for account in rows:
            if account.provider not in PROVIDERS or not re.fullmatch(r"[0-9a-f]{64}", account.key):
                raise ValueError("Invalid AgentBar account")
            self._accounts[account.key] = account

    def accounts(self):
        with self.lock:
            return dict(self._accounts)

    def is_active(self, key):
        with self.lock:
            account = self._accounts.get(key)
            return bool(account and account.enabled and account.token)

    def _login_key(self, account):
        if account.provider == "codex":
            # 同一 ChatGPT 账户 ID 可能对应多位成员，或同一成员的不同工作区。
            matches = [saved.key for saved in self._accounts.values()
                       if saved.provider == "codex" and saved.token and saved.same_codex_account(account)]
            if len(matches) > 1:
                raise LoginError("无法区分此账户的工作区，请改用登录链接并选择工作区。")
            if matches:
                return matches[0]
            existing = self._accounts.get(account.key)
            if existing and existing.token:
                space = account.space_id or account.space_name or ""
                return account_key("codex", account.key + ":" + space.lower())
            if not existing and "@" in account.label:
                # 旧 ID token 缺少 sub 时，历史键使用账户 ID 和邮箱。
                email_key = account_key("codex", account.account_id + ":" + account.label)
                legacy = self._accounts.get(email_key)
                if legacy and not legacy.token:
                    return email_key
        elif account.provider == "githubCopilot":
            # 旧版 GitHub 以登录名作为身份，新登录优先使用不随改名变化的用户 ID。
            for saved in self._accounts.values():
                if saved.provider == account.provider and saved.subject == account.subject:
                    return saved.key
            old_key = account_key(account.provider, account.label.lstrip("@"))
            legacy = self._accounts.get(old_key)
            if legacy and not legacy.token:
                return old_key
        elif account.provider in ("zai", "junie"):
            for saved in self._accounts.values():
                if saved.provider == account.provider and saved.token == account.token:
                    return saved.key
        return account.key

    def sign_in(self, account, expected_key=None):
        with self.lock:
            key = self._login_key(account)
            if expected_key is not None:
                target = self._accounts.get(expected_key)
                if not target or not target.enabled or target.provider != account.provider:
                    raise LoginError("该账户已停止采样，请在「添加账户」中恢复采样或重新登录。")
                if account.provider in ("zai", "junie"):
                    if key in self._accounts and key != expected_key:
                        raise LoginError("该令牌已用于其他账户，请选择原账户。")
                    key = expected_key
                elif key != expected_key:
                    raise LoginError("登录的账户或工作区与所选账户不一致。请登录原账户，或选择添加账户。")
            account = replace(account, key=key)
            self._save(account)
            return account

    def set_enabled(self, key, enabled):
        with self.lock:
            account = self._accounts.get(key)
            if not account or (enabled and not account.token):
                raise LoginError("请先登录此账户。")
            account = replace(account, enabled=enabled)
            self._save(account)
            return account

    def refresh(self, previous, updated):
        with self.lock:
            if self._accounts.get(previous.key) != previous or updated.key != previous.key:
                raise LoginError("账户已变更，请重新加载。")
            self._save(updated)

    def _save(self, account):
        updated = dict(self._accounts)
        updated[account.key] = account
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        fd, temporary = tempfile.mkstemp(prefix=".credentials-", dir=str(self.path.parent))
        try:
            with os.fdopen(fd, "w") as stream:
                json.dump([asdict(row) for row in updated.values()], stream, allow_nan=False)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, str(self.path))
            self._accounts = updated
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
