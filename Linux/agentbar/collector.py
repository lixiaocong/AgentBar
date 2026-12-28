"""A continuously running, browser-independent collector with isolated failures."""
from __future__ import annotations

import copy
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from .credentials import LoginError
from .models import PROVIDERS
from .oauth import BrowserLogins, TOKEN_URLS
from .providers import ProviderClient, ProviderError, codex_space_label


def initial_status(account):
    state = dict(account.public(), snapshot=None, error=None, needsLogin=not account.token)
    if not account.token:
        state["error"] = "请在 AgentBar 登录原账户，继续记录用量。"
    return state


class Collector:
    def __init__(self, store, history, interval=60, client=None, logins=None):
        self.store, self.history, self.interval = store, history, interval
        self.client = client or ProviderClient()
        self.logins = logins or BrowserLogins()
        self.lock = threading.Lock()
        self.refresh_lock = threading.Lock()
        self.stop_event = threading.Event()
        self.wake = threading.Event()
        self.statuses = {key: initial_status(account) for key, account in store.accounts().items() if account.enabled}
        self.errors = []
        self.next_due = {}
        self.failures = {}
        self.started_at = time.time()
        self.thread = None

    def start(self):
        self.thread = threading.Thread(target=self.run, name="quota-collector", daemon=True)
        self.thread.start()

    def stop(self):
        self.stop_event.set()
        self.wake.set()
        if self.thread:
            self.thread.join(timeout=90)

    def request_refresh(self):
        # 浏览器只能唤醒定时器，不能绕过 API 轮询间隔或退避限制。
        self.wake.set()

    def available_accounts(self):
        return dict(accounts=[dict(account.public(), selected=account.enabled)
                              for account in self.store.accounts().values() if account.token])

    def history_accounts(self):
        saved = self.store.accounts()
        rows = self.history.accounts()
        for row in rows:
            account = saved.get(row["key"])
            if account:
                row["space"] = account.space_name
            if row["provider"] == "codex":
                row["spaceLabel"] = codex_space_label(row["plan"], row.get("space"))
        return rows

    def delete_account_history(self, key):
        # 等待正在采样的请求完成写入，保留账户的启用状态和下次采样时间。
        with self.refresh_lock:
            return self.history.delete_account_history(key)

    def sign_in(self, account, expected_key=None):
        # 登录、停止采样和采样串行，避免旧请求覆盖新凭据或在停止后写入历史。
        with self.refresh_lock:
            account = self.store.sign_in(account, expected_key)
            self._account_changed(account)
            return account.key

    def set_account(self, key, enabled):
        with self.refresh_lock:
            account = self.store.set_enabled(key, enabled)
            self._account_changed(account)

    def _account_changed(self, account):
        self.next_due.pop(account.key, None)
        self.failures.pop(account.key, None)
        with self.lock:
            if account.enabled:
                self.statuses[account.key] = initial_status(account)
            else:
                self.statuses.pop(account.key, None)
        self.wake.set()

    def run(self):
        while not self.stop_event.is_set():
            try:
                self.collect_once()
            except Exception:
                with self.lock:
                    self.errors = ["采样失败，服务器将在下一轮重试。"]
            self.wake.wait(1)
            self.wake.clear()

    def collect_once(self):
        with self.refresh_lock:
            now = time.time()
            due = [account for account in self.store.accounts().values()
                   if account.enabled and account.token and self.next_due.get(account.key, 0) <= now]
            if due:
                with ThreadPoolExecutor(max_workers=6) as pool:
                    list(pool.map(self.collect_account, due))
            with self.lock:
                self.errors = []

    def _renew(self, account):
        updated = self.logins.refresh(account)
        self.store.refresh(account, updated)
        return updated

    def _load(self, account):
        renewable = account.refresh_token and account.provider in TOKEN_URLS
        margin = 300 if account.provider == "claude" else 60
        if renewable and account.expires_at is not None and account.expires_at <= time.time() + margin:
            return self.client.load(self._renew(account))
        try:
            return self.client.load(account)
        except ProviderError as error:
            if error.status != 401 or not renewable:
                raise
        return self.client.load(self._renew(account))

    def collect_account(self, account):
        with self.lock:
            state = dict(self.statuses[account.key])
        try:
            state["snapshot"] = self._load(account)
            state["error"] = None
            state["needsLogin"] = False
            self.failures[account.key] = 0
            try:
                self.history.record(account.key, state["snapshot"])
                state["historyError"] = None
            except Exception:
                state["historyError"] = "Could not write quota history; live usage is still available."
        except Exception as error:
            # 只展示经过筛选的错误，避免将凭据或上游响应写到日志和 API。
            state["needsLogin"] = isinstance(error, LoginError) or (
                isinstance(error, ProviderError) and error.status == 401)
            if isinstance(error, LoginError):
                state["error"] = str(error)
            elif state["needsLogin"]:
                state["error"] = "%s 登录已失效（HTTP 401），请重新授权。" % PROVIDERS[account.provider]
            elif isinstance(error, ProviderError):
                state["error"] = str(error)
            else:
                state["error"] = "无法更新用量，请检查网络和服务器存储。"
            self.failures[account.key] = min(self.failures.get(account.key, 0) + 1, 6)
        state["lastAttemptAt"] = time.time()
        state["nextPollAt"] = time.time() + min(3600, self.interval * 2 ** self.failures.get(account.key, 0))
        self.next_due[account.key] = state["nextPollAt"]
        with self.lock:
            self.statuses[account.key] = state

    def state(self):
        with self.lock:
            accounts = sorted(copy.deepcopy(list(self.statuses.values())),
                              key=lambda state: (list(PROVIDERS).index(state["provider"]), state["label"]))
            errors = list(self.errors)
        try:
            history = self.history.stats()
        except Exception:
            history = None
            errors.append("Could not read history statistics.")
        return dict(accounts=accounts, errors=errors, interval=self.interval,
                    startedAt=self.started_at, serverTime=time.time(), history=history)
