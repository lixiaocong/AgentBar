import base64
import hashlib
import hmac
import json
import sqlite3
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from http.cookies import SimpleCookie
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, urlopen

from agentbar.accounts import AccountStore
from agentbar.collector import Collector
from agentbar.credentials import LoginError, account_key, codex_credential
from agentbar.history import HistoryStore, normalize, downsample
from agentbar.oauth import BrowserLogins, token_account
from agentbar.models import metric, snapshot, timestamp
from agentbar.providers import (ProviderClient, ProviderError, decode_codex, decode_copilot,
                               decode_gemini, decode_claude, decode_zai, decode_junie, decode_reset_credits)
from agentbar.server import Server, access_key, SESSION_COOKIE_MAX_AGE


FIXTURES = Path(__file__).resolve().parents[2] / "Shared/AgentBarFixtures"


def fixture(name):
    return json.loads((FIXTURES / name).read_text())


def jwt(**claims):
    payload = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
    return "header." + payload + ".signature"


def codex_tokens(user="first-user", workspace="workspace", access="private-test-value", space=None):
    auth = {"chatgpt_account_id": workspace}
    if space:
        auth.update(current_organization_id=space, organizations=[
            {"id": "default", "is_default": True}, {"id": space, "title": space}])
    return {"access_token": access, "refresh_token": "refresh-test-value",
            "id_token": jwt(sub=user, email=user + "@example.com", **{"https://api.openai.com/auth": auth})}


def quota(used=20, now=1000, reset=2000, label="dev@example.com", unlimited=False):
    return snapshot("codex", label, "pro", [metric("window-300", "5 hour window", used, reset,
                                                   unlimited=unlimited)], "Test API", now)


class ProviderTests(unittest.TestCase):
    def assert_metrics(self, result, expected):
        self.assertEqual(result["provider"], expected["provider"])
        self.assertEqual(result["planType"], expected["planType"])
        for actual, wanted in zip(result["metrics"], expected["metrics"]):
            for key, value in wanted.items():
                self.assertEqual(actual[key], value, key)

    def test_shared_codex_fixture_and_reserve(self):
        data = fixture("codex/usage-team.json")
        result = decode_codex(data, "Account test")
        self.assertEqual(len(result["metrics"]), 2)
        self.assert_metrics(result, fixture("expected/codex-team.json"))
        data["additional_rate_limits"] = [{"limit_name": "GPT Reserve", "rate_limit": data["rate_limit"]}]
        result = decode_codex(data, "Account test")
        self.assertEqual(len(result["metrics"]), 3)
        self.assertFalse(result["metrics"][2]["participatesInOverallQuotaStatus"])
        self.assertNotIn("additional-1-window-10080", [item["id"] for item in result["metrics"]])
        with self.assertRaises(ProviderError):
            decode_codex({}, "Test")

    def test_codex_reset_credit_fixture_matches_desktop_dates_and_statuses(self):
        credits = decode_reset_credits(fixture("codex/reset-credits.json"))
        self.assertEqual(credits["availableCount"], 3)
        available = sorted([credit for credit in credits["credits"] if credit["status"] == "available"], key=lambda c: c["expiresAt"])
        self.assertEqual([credit["idSuffix"] for credit in available], ["e2907349", "0284334e"])
        self.assertAlmostEqual(available[1]["expiresAt"], 1785109119.931028, places=3)
        self.assertNotIn("id", credits["credits"][0])
        self.assertEqual(decode_reset_credits({"available_count": None, "credits": fixture("codex/reset-credits.json")["credits"]})["availableCount"], 2)

    def test_codex_reset_credit_fetch_is_read_only_and_optional(self):
        credential = codex_credential(codex_tokens())
        calls = []
        def request(url, token, **kwargs):
            calls.append((url, kwargs))
            if url.endswith("/usage"):
                return fixture("codex/usage-team.json")
            return fixture("codex/reset-credits.json")
        result = ProviderClient(request).load(credential)
        self.assertEqual(result["resetCredits"]["availableCount"], 3)
        self.assertEqual(calls[-1][1]["headers"]["originator"], "Codex Desktop")
        self.assertEqual(calls[-1][1]["headers"]["OAI-Product-Sku"], "CODEX")
        def unavailable(url, token, **kwargs):
            if url.endswith("/usage"):
                return fixture("codex/usage-team.json")
            raise ProviderError("HTTP 404", 404)
        result = ProviderClient(unavailable).load(credential)
        self.assertEqual(len(result["metrics"]), 2)
        self.assertIsNone(result["resetCredits"])

    def test_codex_space_badges_and_dynamic_reserve_label_match_desktop(self):
        data = fixture("codex/usage-team.json")
        self.assertEqual(decode_codex(data, "Test", space="NewsBreak workspace #1")["spaceLabel"], "NewsBreak · Team")
        data["plan_type"] = "prolite"
        self.assertEqual(decode_codex(data, "Test")["spaceLabel"], "Personal Pro")
        data["additional_rate_limits"] = [{"metered_feature": "gpt_reserve", "rate_limit": data["rate_limit"]}]
        reserve = decode_codex(data, "Test")["metrics"][2]
        self.assertTrue(reserve["title"].startswith("GPT Reserve"))
        self.assertFalse(reserve["participatesInOverallQuotaStatus"])

    def test_codex_pro_filters_monthly_windows_from_usage(self):
        data = {"rate_limit": {"primary_window": {
            "used_percent": 90, "limit_window_seconds": 30 * 86400, "reset_at": 1796000000}}}
        for plan in ("pro", "prolite", "self_serve_business_prolite", "Personal Pro", " PRO ", "plus", "team"):
            result = decode_codex(dict(data, plan_type=plan), "Test")
            if plan in ("plus", "team"):
                self.assertEqual([item["id"] for item in result["metrics"]], ["window-43200"])
            else:
                self.assertEqual(result["metrics"], [])
                self.assertEqual(result["sourceSummary"], "No active Codex quota windows")

    def test_copilot_dynamic_unlimited_and_missing_remaining(self):
        data = fixture("copilot/premium.json")
        self.assert_metrics(decode_copilot(data, "Fallback"), fixture("expected/copilot-premium.json"))
        quota = data["quota_snapshots"]["premium_interactions"]
        quota["unlimited"] = True
        self.assertTrue(decode_copilot(data, "Fallback")["metrics"][0]["isUnlimited"])
        quota["unlimited"] = False
        quota.pop("remaining")
        self.assertEqual(decode_copilot(data, "Fallback")["metrics"][0]["usedPercent"], 50)

    def test_gemini_filters_unavailable_epoch_bucket(self):
        result = decode_gemini(fixture("gemini/code-assist-free.json"), fixture("gemini/quota-free.json"), "test@example.com")
        self.assertEqual(len(result["metrics"]), 2)
        self.assert_metrics(result, fixture("expected/gemini-free.json"))

    def test_claude_accepts_new_windows_and_ignores_disabled(self):
        data = fixture("claude/usage.json")
        result = decode_claude(data, "dev@example.com", {"subscription_type": "claude_max"})
        self.assert_metrics(result, fixture("expected/claude-usage.json"))
        data["new_model"] = {"utilization": 3.2}
        data["disabled"] = {"utilization": 100, "is_enabled": False}
        result = decode_claude(data, "Test")
        self.assertIn("claude-new_model", [m["id"] for m in result["metrics"]])
        self.assertNotIn("claude-disabled", [m["id"] for m in result["metrics"]])

    def test_zai_and_junie_balance(self):
        result = decode_zai(fixture("zai/quota-limit.json"), "Z.ai")
        self.assertEqual([m["usedPercent"] for m in result["metrics"]], [8, 37, 25])
        self.assertEqual(result["metrics"][0]["resetsAt"], 1781661646.979)
        result = decode_junie(fixture("junie/auth-info.json"), "Test", fixture("junie/quota.json"))
        self.assert_metrics(result, fixture("expected/junie-pro.json"))
        self.assertEqual(decode_junie({"balanceLeft": 123}, "Test")["metrics"], [])

    def test_timestamp_offsets_and_percentage_validation(self):
        self.assertEqual(timestamp("2026-01-01T08:00:00+08:00"), timestamp("2026-01-01T00:00:00Z"))
        with self.assertRaises(ValueError):
            metric("x", "x", float("nan"))


class BrowserLoginTests(unittest.TestCase):
    def test_codex_device_grant_limits_polling_and_keeps_private_values_server_side(self):
        calls = []
        def request(url, body, **options):
            calls.append(url)
            if url.endswith("/usercode"):
                return {"device_auth_id": "private-device-id", "usercode": "DEMO", "interval": "5"}
            if url.endswith("/deviceauth/token"):
                self.assertEqual(body, {"device_auth_id": "private-device-id", "user_code": "DEMO"})
                if len(calls) == 2:
                    raise ProviderError("pending", 403)
                return {"authorization_code": "approved", "code_verifier": "proof"}
            self.assertTrue(options["form"])
            self.assertEqual(body["redirect_uri"], "https://auth.openai.com/deviceauth/callback")
            self.assertEqual(body["code_verifier"], "proof")
            self.assertEqual(body["code"], "approved")
            return codex_tokens()
        logins = BrowserLogins(request)
        with patch("agentbar.oauth.time.monotonic", return_value=0) as clock:
            result = logins.start("browser", "codex")
            self.assertNotIn("private-device-id", json.dumps(result))
            self.assertEqual(result["userCode"], "DEMO")
            self.assertEqual(result["authorizationUrl"], "https://auth.openai.com/codex/device")
            login_id = result["loginId"]
            self.assertIsNone(logins.complete("browser", login_id)[1])
            self.assertEqual(len(calls), 1)
            clock.return_value = 5
            self.assertIsNone(logins.complete("browser", login_id)[1])
            clock.return_value = 10
            self.assertEqual(logins.complete("browser", login_id)[1].label, "first-user@example.com")
            with self.assertRaises(LoginError):
                logins.complete("browser", login_id)

    def test_codex_pkce_rejects_wrong_redirect_state_duplicates_and_replay(self):
        bodies = []
        def exchange(url, body, **kwargs):
            bodies.append(body)
            return codex_tokens()
        logins = BrowserLogins(exchange)
        result = logins.start("one", "codex", "browser")
        params = parse_qs(urlsplit(result["authorizationUrl"]).query)
        self.assertEqual(params["code_challenge_method"], ["S256"])
        self.assertEqual(params["prompt"], ["login consent"])
        self.assertNotIn("code_verifier", params)
        login_id = result["loginId"]
        callback = result["callbackUrl"] + "?code=auth-code&state=" + params["state"][0]
        for wrong in (callback + "x", callback + "&code=another", callback.replace("localhost", "example.org"),
                      callback.replace("1457", "1455"), callback + "#fragment", "auth-code"):
            with self.assertRaises(LoginError):
                logins.complete("one", login_id, wrong)
        self.assertFalse(bodies)
        logins.complete("one", login_id, callback)
        challenge = hashlib.sha256(bodies[0]["code_verifier"].encode()).digest()
        self.assertEqual(params["code_challenge"], [base64.urlsafe_b64encode(challenge).decode().rstrip("=")])
        with self.assertRaises(LoginError):
            logins.complete("one", login_id, callback)

    def test_cancel_and_expiry_are_bound_to_the_initiating_session(self):
        logins = BrowserLogins()
        with patch("agentbar.oauth.time.monotonic", return_value=0) as clock:
            login_id = logins.start("one", "codex", "browser")["loginId"]
            logins.cancel("two", login_id)
            self.assertIn(login_id, logins.pending)
            logins.cancel("one", login_id)
            self.assertNotIn(login_id, logins.pending)
            login_id = logins.start("one", "codex", "browser")["loginId"]
            clock.return_value = 901
            with self.assertRaisesRegex(LoginError, "过期"):
                logins.complete("one", login_id)

    def test_github_device_slow_down_and_identity(self):
        responses = iter([{"device_code": "server-only", "user_code": "DEMO", "interval": 4},
                          {"error": "slow_down"}, {"access_token": "example"}, {"login": "octocat", "id": 8}])
        logins = BrowserLogins(lambda *args, **kwargs: next(responses))
        with patch("agentbar.oauth.time.monotonic", return_value=0) as clock:
            result = logins.start("one", "githubCopilot")
            self.assertNotIn("server-only", json.dumps(result))
            clock.return_value = 4
            self.assertEqual(logins.complete("one", result["loginId"])[0].interval, 9)
            clock.return_value = 13
            account = logins.complete("one", result["loginId"])[1]
            self.assertEqual(account.key, account_key("githubCopilot", "8"))
            self.assertEqual(account.label, "@octocat")

    def test_google_and_claude_exchange_and_renewal(self):
        with patch("agentbar.oauth.gemini_client", return_value={"client_id": "sample", "client_secret": "private"}):
            for provider in ("claude", "gemini"):
                def request(url, token=None, body=None, form=False, **options):
                    if body:
                        self.assertEqual(form, provider == "gemini")
                        if provider == "gemini":
                            self.assertEqual(body["client_secret"], "private")
                        elif body["grant_type"] == "authorization_code":
                            self.assertEqual(body["state"], params["state"][0])
                        if body["grant_type"] == "refresh_token":
                            return {"access_token": "updated"}
                        return {"access_token": "example", "refresh_token": "example-refresh", "expires_in": 3600}
                    self.assertEqual(token, "example")
                    if provider == "claude":
                        return {"account": {"uuid": "user", "email_address": "sample@example.com"}}
                    return {"id": "user", "email": "sample@example.com"}
                logins = BrowserLogins(request)
                result = logins.start("one", provider)
                self.assertNotIn("private", json.dumps(result))
                params = parse_qs(urlsplit(result["authorizationUrl"]).query)
                callback = result["callbackUrl"] + "?state=" + params["state"][0] + "&code=test"
                account = logins.complete("one", result["loginId"], callback)[1]
                self.assertEqual(account.label, "sample@example.com")
                updated = logins.refresh(account)
                self.assertEqual(updated.token, "updated")
                self.assertEqual(updated.refresh_token, account.refresh_token)

    def test_manual_tokens_are_limited_to_desktop_token_providers(self):
        for provider in ("zai", "junie"):
            account = token_account(provider, "Bearer sample-value")
            self.assertNotIn("sample-value", json.dumps(account.public()))
            self.assertEqual(token_account(provider, "sample-value"), account)
        for provider in ("codex", "gemini", "claude", "githubCopilot"):
            with self.assertRaises(LoginError):
                token_account(provider, "sample")


class AccountTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.history = HistoryStore(self.root / "data/history.sqlite3")
        self.store = AccountStore(self.root / "data")

    def tearDown(self):
        self.temporary.cleanup()

    def enable(self):
        return self.store.sign_in(codex_credential(codex_tokens()))

    def test_codex_business_plan_label_for_live_and_archived_accounts(self):
        account = self.store.sign_in(codex_credential(codex_tokens(space="Acme Workspace #123")))
        plan = "self_serve_business_prolite"
        data = dict(fixture("codex/usage-team.json"), plan_type=plan)
        result = decode_codex(data, "Test", space=account.space_name)
        self.assertEqual(result["planType"], plan)
        self.assertEqual(result["spaceLabel"], "Acme · Business")
        self.history.record(account.key, result)
        self.history.record("archived", result)
        rows = {row["key"]: row for row in Collector(self.store, self.history).history_accounts()}
        self.assertEqual(rows[account.key]["spaceLabel"], result["spaceLabel"])
        self.assertEqual(rows["archived"]["spaceLabel"], "Business")
        self.assertEqual(rows["archived"]["plan"], plan)

    def test_legacy_selection_requires_sign_in_and_reuses_history(self):
        key = hashlib.sha256(b"codex::workspace:first-user").hexdigest()
        self.history.record(key, quota())
        legacy = self.store.path.with_name("accounts.json")
        legacy.write_text(json.dumps({key: {"provider": "codex", "label": "old"}}))
        cli = self.root / ".codex/auth.json"
        cli.parent.mkdir()
        cli.write_text(json.dumps({"tokens": codex_tokens()}))
        with patch.dict("os.environ", {"CODEX_HOME": str(cli.parent)}):
            store = AccountStore(self.store.path.parent)
            collector = Collector(store, self.history)
            collector.collect_once()
            self.assertEqual(collector.available_accounts()["accounts"], [])
            self.assertTrue(collector.state()["accounts"][0]["needsLogin"])
            self.assertFalse(store.is_active(key))
            with self.assertRaises(LoginError):
                collector.sign_in(codex_credential(codex_tokens("other")), expected_key=key)
            self.assertEqual(collector.sign_in(codex_credential(codex_tokens()), expected_key=key), key)
            self.assertTrue(store.is_active(key))
            self.assertEqual(self.history.query(key)["windows"][0]["sampleCount"], 1)
            self.assertEqual(json.loads(cli.read_text()), {"tokens": codex_tokens()})
            self.assertNotIn("private-test-value", legacy.read_text())

    def test_separate_members_and_spaces_relogin_and_restart(self):
        first = self.store.sign_in(codex_credential(codex_tokens(space="one")))
        second = self.store.sign_in(codex_credential(codex_tokens(user="second", space="one")))
        third = self.store.sign_in(codex_credential(codex_tokens(space="two")))
        self.assertEqual(len({first.key, second.key, third.key}), 3)
        self.assertEqual(third.space_name, "two")
        with self.assertRaises(LoginError):
            self.store.sign_in(third, first.key)
        updated = self.store.sign_in(codex_credential(codex_tokens(access="new", space="two")), third.key)
        self.assertEqual(updated.key, third.key)
        saved = AccountStore(self.store.path.parent).accounts()
        self.assertEqual(len(saved), 3)
        self.assertEqual(saved[first.key].token, first.token)
        self.assertEqual(saved[third.key].token, "new")
        self.assertNotIn(first.token, repr(first))
        self.assertEqual(self.store.path.stat().st_mode & 0o777, 0o600)
        with self.assertRaisesRegex(LoginError, "无法区分"):
            self.store.sign_in(codex_credential(codex_tokens()))
        self.history.record(first.key, quota())
        self.history.record(third.key, quota())
        self.assertEqual({row["space"] for row in Collector(self.store, self.history).history_accounts()}, {"one", "two"})

    def test_legacy_email_identity_and_missing_id_token_on_refresh(self):
        key = account_key("codex", "workspace:first-user@example.com")
        legacy = self.store.path.with_name("accounts.json")
        legacy.write_text(json.dumps({key: {"provider": "codex", "label": "custom"}}))
        store = AccountStore(self.store.path.parent)
        original = store.sign_in(codex_credential(codex_tokens()), key)
        self.assertEqual(original.key, key)
        wrong = jwt(**{"https://api.openai.com/auth": {"chatgpt_account_id": "other"}})
        with self.assertRaises(LoginError):
            codex_credential({"access_token": wrong}, original)
        renewed = codex_credential({"access_token": "updated"}, original)
        self.assertEqual(renewed.key, key)
        self.assertEqual(renewed.refresh_token, original.refresh_token)

    def test_concurrent_renewals_survive_restart_and_stale_updates_are_rejected(self):
        accounts = [self.store.sign_in(codex_credential(codex_tokens(user=str(i)))) for i in range(4)]
        def renew(account):
            updated = codex_credential({"access_token": "new-" + account.subject}, account)
            self.store.refresh(account, updated)
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(renew, accounts))
        with self.assertRaises(LoginError):
            renew(accounts[0])
        saved = AccountStore(self.store.path.parent).accounts()
        self.assertEqual({row.token for row in saved.values()}, {"new-0", "new-1", "new-2", "new-3"})

    def test_interrupted_save_keeps_old_credentials(self):
        original = self.enable()
        with patch("agentbar.accounts.os.replace", side_effect=OSError):
            with self.assertRaises(OSError):
                self.store.sign_in(codex_credential(codex_tokens(access="new")))
        self.assertEqual(self.store.accounts()[original.key], original)
        self.assertEqual(AccountStore(self.store.path.parent).accounts()[original.key], original)
        self.assertFalse(list(self.store.path.parent.glob(".credentials-*")))

    def test_unconfigured_accounts_not_collected_remove_preserves_history_and_login(self):
        calls = []
        class Client:
            def load(self, account):
                calls.append(account.key)
                return quota(now=time.time())
        collector = Collector(self.store, self.history, client=Client())
        collector.collect_once()
        self.assertEqual(calls, [])
        key = collector.sign_in(codex_credential(codex_tokens()))
        collector.collect_once()
        self.assertEqual(calls, [key])
        collector.set_account(key, False)
        collector.collect_once()
        self.assertEqual(calls, [key])
        self.assertEqual(collector.state()["accounts"], [])
        self.assertEqual(self.history.accounts()[0]["key"], key)
        store = AccountStore(self.store.path.parent)
        self.assertFalse(store.is_active(key))
        restarted = Collector(store, self.history, client=Client())
        self.assertFalse(restarted.available_accounts()["accounts"][0]["selected"])
        restarted.set_account(key, True)
        restarted.collect_once()
        self.assertEqual(calls, [key, key])
        self.assertEqual(self.history.stats()["sampleCount"], 2)

    def test_background_sampling_without_browser_and_restart_persistence(self):
        account = self.enable()
        called = threading.Event()
        calls = []
        class Client:
            def load(self, credential):
                calls.append(credential.key)
                if len(calls) >= 2:
                    called.set()
                return quota(used=20 + len(calls), now=time.time())
        collector = Collector(self.store, self.history, interval=.03, client=Client())
        collector.start()
        self.assertTrue(called.wait(3))
        collector.stop()
        self.assertGreaterEqual(self.history.stats()["sampleCount"], 2)
        self.assertIn(account.key, AccountStore(self.store.path.parent).accounts())
        self.assertEqual(HistoryStore(self.history.path).stats()["sampleCount"], len(calls))

    def test_401_refresh_rotates_tokens_and_retries_only_once(self):
        first = self.enable()
        calls = []
        def request(url, token=None, body=None, **kwargs):
            if url.endswith("/oauth/token"):
                self.assertEqual(body["refresh_token"], first.refresh_token)
                self.assertTrue(kwargs["form"])
                return {"access_token": "rotated", "refresh_token": "rotated-refresh", "expires_in": 3600}
            if url.endswith("/usage"):
                calls.append(token)
                self.assertEqual(kwargs["headers"]["ChatGPT-Account-Id"], first.account_id)
                if token == first.token:
                    raise ProviderError("Unauthorized", 401)
                return fixture("codex/usage-team.json")
            return {}
        collector = Collector(self.store, self.history, client=ProviderClient(request), logins=BrowserLogins(request))
        collector.collect_once()
        self.assertEqual(calls, [first.token, "rotated"])
        saved = AccountStore(self.store.path.parent).accounts()[first.key]
        self.assertEqual(saved.refresh_token, "rotated-refresh")
        self.assertEqual(saved.token, "rotated")
        self.assertFalse(collector.state()["accounts"][0]["needsLogin"])
        self.assertEqual(self.history.stats()["sampleCount"], 2)
        self.assertNotIn("rotated", json.dumps(collector.state()))

    def test_expiring_logins_refresh_independently_and_refuse_identity_changes(self):
        first = self.store.sign_in(codex_credential(dict(codex_tokens(), expires_in=10)))
        second = self.store.sign_in(codex_credential(dict(codex_tokens("other"), expires_in=5, refresh_token="other")))
        def request(url, token=None, body=None, **kwargs):
            if url.endswith("/oauth/token"):
                if body["refresh_token"] == first.refresh_token:
                    return codex_tokens(user="wrong")
                return {"access_token": "new-access", "expires_in": 3600}
            if url.endswith("/usage"):
                self.assertEqual(token, "new-access")
                return fixture("codex/usage-team.json")
            return {}
        collector = Collector(self.store, self.history, client=ProviderClient(request), logins=BrowserLogins(request))
        collector.collect_once()
        states = {a["key"]: a for a in collector.state()["accounts"]}
        self.assertTrue(states[first.key]["needsLogin"])
        self.assertFalse(states[second.key]["needsLogin"])
        saved = AccountStore(self.store.path.parent).accounts()
        self.assertEqual(saved[first.key], first)
        self.assertEqual(saved[second.key].refresh_token, second.refresh_token)
        self.assertEqual(saved[second.key].token, "new-access")
        self.assertEqual([a["key"] for a in self.history.accounts()], [second.key])

    def test_relogin_clears_401_and_backoff_without_exposing_errors(self):
        account = self.enable()
        class Client:
            def load(self, credential):
                if credential.token == account.token:
                    raise ProviderError("Unauthorized", 401)
                return quota(now=time.time())
        def revoked(*args, **kwargs):
            raise ProviderError("private-test-value", 400)
        collector = Collector(self.store, self.history, interval=3600, client=Client(), logins=BrowserLogins(revoked))
        collector.collect_once()
        state = collector.state()["accounts"][0]
        self.assertTrue(state["needsLogin"])
        self.assertNotIn("private-test-value", json.dumps(state))
        self.assertEqual(self.history.stats()["sampleCount"], 0)
        collector.sign_in(codex_credential(codex_tokens(access="new")), account.key)
        collector.collect_once()
        self.assertFalse(collector.state()["accounts"][0]["needsLogin"])
        self.assertEqual(self.history.stats()["sampleCount"], 1)

    def test_remove_waits_for_inflight_collection_and_then_stops_future_writes(self):
        account = self.enable()
        started, release = threading.Event(), threading.Event()
        class Client:
            def load(self, credential):
                started.set()
                release.wait(3)
                return quota(now=time.time())
        collector = Collector(self.store, self.history, client=Client())
        with ThreadPoolExecutor(max_workers=2) as pool:
            collecting = pool.submit(collector.collect_once)
            self.assertTrue(started.wait(3))
            removing = pool.submit(collector.set_account, account.key, False)
            self.assertFalse(removing.done())
            release.set()
            collecting.result(timeout=3)
            removing.result(timeout=3)
        count = self.history.stats()["sampleCount"]
        collector.collect_once()
        self.assertEqual(self.history.stats()["sampleCount"], count)
        self.assertEqual(collector.state()["accounts"], [])

    def test_delete_stopped_workspace_history_preserves_login_and_other_workspace(self):
        first, second = [self.store.sign_in(codex_credential(codex_tokens(space=name)))
                         for name in ("one", "two")]
        self.assertEqual(first.label, second.label)
        class Client:
            def load(self, account):
                return quota(now=3000)
        collector = Collector(self.store, self.history, client=Client())
        for account in (first, second):
            self.history.record(account.key, quota(now=1000))
        collector.set_account(first.key, False)
        saved = self.store.path.read_bytes()
        other = self.history.query(second.key, now=2000)
        self.assertEqual(collector.delete_account_history(first.key), dict(windowCount=1, sampleCount=1))
        self.assertEqual(self.store.path.read_bytes(), saved)
        self.assertFalse(self.store.is_active(first.key))
        self.assertEqual(self.history.query(second.key, now=2000), other)
        self.assertEqual([row["key"] for row in collector.history_accounts()], [second.key])
        collector.set_account(first.key, True)
        collector.collect_once()
        rows = self.history.query(first.key, now=3100)["windows"][0]["samples"]
        self.assertEqual([row["sampled_at"] for row in rows], [3000])
        self.assertEqual(rows[0]["event"], "initial")

    def test_delete_active_history_waits_for_collection_and_preserves_sampling(self):
        account = self.enable()
        started, release = threading.Event(), threading.Event()
        class Client:
            def load(self, credential):
                started.set()
                release.wait(3)
                return quota(now=time.time())
        collector = Collector(self.store, self.history, interval=10, client=Client())
        with ThreadPoolExecutor(max_workers=2) as pool:
            collecting = pool.submit(collector.collect_once)
            self.assertTrue(started.wait(3))
            deleting = pool.submit(collector.delete_account_history, account.key)
            self.assertFalse(deleting.done())
            release.set()
            collecting.result(timeout=3)
            self.assertEqual(deleting.result(timeout=3), dict(windowCount=1, sampleCount=1))
        self.assertTrue(self.store.is_active(account.key))
        self.assertIsNotNone(collector.state()["accounts"][0]["snapshot"])
        collector.collect_once()
        self.assertEqual(self.history.stats()["sampleCount"], 0)
        with patch("agentbar.collector.time.time", return_value=collector.next_due[account.key] + 1):
            collector.collect_once()
        self.assertEqual(self.history.stats()["sampleCount"], 1)

    def test_failure_isolation_and_history_write_failure_does_not_hide_live_snapshot(self):
        account = self.enable()
        class BrokenHistory:
            def record(self, *args):
                raise OSError("private-test-value")
        class Client:
            def load(self, credential):
                return quota()
        collector = Collector(self.store, BrokenHistory(), client=Client())
        collector.collect_account(account)
        state = collector.statuses[account.key]
        self.assertIsNotNone(state["snapshot"])
        self.assertIsNone(state["error"])
        self.assertNotIn("private-test-value", state["historyError"])

    def test_provider_failure_does_not_block_another_account(self):
        first = self.enable()
        second = self.store.sign_in(codex_credential(codex_tokens(workspace="second-workspace")))
        class Client:
            def load(self, account):
                if account.key == first.key:
                    raise ProviderError("Provider returned HTTP 429", 429)
                return quota(now=time.time())
        collector = Collector(self.store, self.history, client=Client())
        collector.collect_once()
        states = {account["key"]: account for account in collector.state()["accounts"]}
        self.assertIsNotNone(states[first.key]["error"])
        self.assertIsNone(states[second.key]["error"])
        self.assertGreater(states[first.key]["nextPollAt"], states[second.key]["nextPollAt"])
        self.assertEqual(self.history.stats()["sampleCount"], 1)

    def test_http_authentication_account_management_and_no_credentials_in_responses(self):
        class Client:
            def load(self, credential):
                return quota(now=time.time())
        def exchange(url, **kwargs):
            return codex_tokens(user=kwargs["body"]["code"])
        collector = Collector(self.store, self.history, client=Client(), logins=BrowserLogins(exchange))
        key = access_key(self.root / "data/web-access-key")
        server = Server(("127.0.0.1", 0), collector, key)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = "http://127.0.0.1:%s" % server.server_port
        def request(path, data=None, headers=None):
            outgoing = {"Content-Type": "application/json", **(headers or {})}
            return urlopen(Request(base + path, data=json.dumps(data).encode() if data is not None else None, headers=outgoing), timeout=5)
        try:
            with self.assertRaises(HTTPError) as denied:
                request("/api/state")
            self.assertEqual(denied.exception.code, 401)
            with self.assertRaises(HTTPError):
                request("/api/session", {"key": "wrong"})
            response = request("/api/session", {"key": key})
            cookie = response.headers["Set-Cookie"]
            self.assertIn("HttpOnly", cookie)
            self.assertIn("SameSite=Strict", cookie)
            headers = {"Cookie": cookie.split(";", 1)[0]}
            start = {"provider": "codex", "method": "browser"}
            with self.assertRaises(HTTPError) as denied:
                request("/api/login/start", start)
            self.assertEqual(denied.exception.code, 401)
            for user in ("first-user", "second-user", "first-user"):
                result = json.load(request("/api/login/start", start, headers))
                state = parse_qs(urlsplit(result["authorizationUrl"]).query)["state"][0]
                auth = {"loginId": result["loginId"],
                        "callback": result["callbackUrl"] + "?state=" + state + "&code=" + user}
                other = {"Cookie": "agentbar_session=" + server.session()}
                with self.assertRaises(HTTPError):
                    request("/api/login/complete", auth, other)
                self.assertEqual(list(json.load(request("/api/login/complete", auth, headers))), ["key"])
                with self.assertRaises(HTTPError):
                    request("/api/login/complete", auth, headers)
            payload = request("/api/available-accounts", headers=headers).read()
            self.assertNotIn(b"private-test-value", payload)
            self.assertNotIn(b"refresh-test-value", payload)
            account = json.loads(payload)["accounts"][0]
            self.assertEqual(len(json.loads(payload)["accounts"]), 2)
            collector.collect_once()
            self.assertNotIn(b"private-test-value", request("/api/state", headers=headers).read())
            self.assertEqual(len(json.load(request("/api/history/accounts", headers=headers))), 2)
            with self.assertRaises(HTTPError) as csrf:
                request("/api/accounts", {"key": account["key"], "enabled": False}, {**headers, "Origin": "https://other.invalid"})
            self.assertEqual(csrf.exception.code, 403)
            request("/api/accounts", {"key": account["key"], "enabled": False}, headers).close()
            self.assertEqual(self.history.stats()["sampleCount"], 2)
            self.assertEqual(len(collector.state()["accounts"]), 1)
            summary = "/api/history/summary?account=" + account["key"]
            delete = "/api/history/delete"
            target = {"key": account["key"]}
            for path, data, auth, status in (
                (summary, None, None, 401),
                (delete, target, None, 401),
                (delete, target, {**headers, "Origin": "https://other.invalid"}, 403),
                (delete, None, headers, 404),
                (delete, {}, headers, 400),
                (delete, {"key": "z" * 64}, headers, 400),
                ("/api/history/summary?account=bad", None, headers, 400),
            ):
                with self.assertRaises(HTTPError) as failure:
                    request(path, data, auth)
                self.assertEqual(failure.exception.code, status)
            counts = json.load(request(summary, headers=headers))
            self.assertEqual(counts, dict(windowCount=1, sampleCount=1))
            with patch.object(self.history, "delete_account_history", side_effect=sqlite3.OperationalError("private")):
                with self.assertRaises(HTTPError) as failed:
                    request(delete, target, headers)
                self.assertEqual(failed.exception.code, 500)
                self.assertNotIn(b"private", failed.exception.read())
            self.assertEqual(json.load(request(delete, target, headers)), counts)
            self.assertEqual(json.load(request(summary, headers=headers)), dict(windowCount=0, sampleCount=0))
            self.assertEqual(json.load(request("/api/state", headers=headers))["history"]["sampleCount"], 1)
            with self.assertRaises(HTTPError) as bad_range:
                request("/api/history?account=" + account["key"] + "&range=bad", headers=headers)
            self.assertEqual(bad_range.exception.code, 400)
            with self.assertRaises(HTTPError):
                request("/../credentials.py", headers=headers)
            self.assertFalse(server.valid_session("0.bad"))
            self.assertFalse(server.valid_session("not-a-session"))
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.key = "test-web-access-key-for-session-tests"
        self.server = Server(("127.0.0.1", 0), None, self.key)

    def tearDown(self):
        self.server.server_close()

    def legacy_session(self, expires):
        payload = str(expires)
        return payload + "." + hmac.new(self.key.encode(), payload.encode(), hashlib.sha256).hexdigest()

    def test_persistent_session_survives_time_and_server_restart_but_not_key_change(self):
        session = self.server.session()
        self.assertNotEqual(session, self.server.session())
        self.assertNotIn(self.key, session)
        with patch("agentbar.server.time.time", return_value=time.time() + 100 * 365 * 86400):
            self.assertTrue(self.server.valid_session(session))
        for key, expected in ((self.key, True), ("replacement-web-access-key-for-tests", False)):
            restarted = Server(("127.0.0.1", 0), None, key)
            try:
                self.assertEqual(restarted.valid_session(session), expected)
            finally:
                restarted.server_close()

    def test_modified_and_malformed_sessions_are_rejected(self):
        session = self.server.session()
        payload, signature = session.rsplit(".", 1)
        for value in (None, 123, "", "not-a-session", "0.bad", "v1.",
                      payload + "." + "0" * 64, payload[:-1] + "." + signature,
                      "v2." + session[3:], session + ".extra", payload + ".非ASCII"):
            self.assertFalse(self.server.valid_session(value), value)

    def test_only_unexpired_legacy_sessions_are_accepted_for_upgrade(self):
        legacy = self.legacy_session(2000)
        with patch("agentbar.server.time.time", return_value=1000):
            self.assertTrue(self.server.valid_session(legacy))
            self.assertFalse(self.server.valid_session(self.legacy_session(1000)))
            self.assertFalse(self.server.valid_session(self.legacy_session(1000 + 43201)))
            self.assertFalse(self.server.valid_session(legacy + "bad"))
        with patch("agentbar.server.time.time", return_value=2000):
            self.assertFalse(self.server.valid_session(legacy))

    def test_http_cookie_is_persistent_renewed_upgraded_and_cleared_on_logout(self):
        class Collector:
            logins = BrowserLogins()
            def state(self):
                return {"accounts": []}
        self.server.collector = Collector()
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        base = "http://127.0.0.1:%s" % self.server.server_port

        def request(path, data=None, cookie=None):
            headers = {"Content-Type": "application/json"}
            if cookie:
                headers["Cookie"] = "agentbar_session=" + cookie
            return urlopen(Request(base + path, headers=headers,
                                   data=json.dumps(data).encode() if data is not None else None), timeout=5)

        def session_cookie(response):
            cookie = SimpleCookie(response.headers["Set-Cookie"])["agentbar_session"]
            self.assertEqual(int(cookie["max-age"]), SESSION_COOKIE_MAX_AGE)
            self.assertTrue(cookie["httponly"])
            self.assertEqual(cookie["samesite"], "Strict")
            return cookie.value

        try:
            with request("/api/session", {"key": self.key}) as response:
                session = session_cookie(response)
            with request("/api/state", cookie=session) as response:
                self.assertEqual(session_cookie(response), session)
            legacy = self.legacy_session(int(time.time()) + 3600)
            with request("/api/state", cookie=legacy) as response:
                upgraded = session_cookie(response)
                self.assertTrue(upgraded.startswith("v1."))
                self.assertTrue(self.server.valid_session(upgraded))
            with request("/api/state", cookie=upgraded) as response:
                self.assertEqual(session_cookie(response), upgraded)
            with request("/api/logout", {}, upgraded) as response:
                cleared = SimpleCookie(response.headers["Set-Cookie"])["agentbar_session"]
                self.assertEqual(cleared.value, "")
                self.assertEqual(cleared["max-age"], "0")
            with self.assertRaises(HTTPError) as denied:
                request("/api/state")
            self.assertEqual(denied.exception.code, 401)
            self.assertIsNone(denied.exception.headers.get("Set-Cookie"))
        finally:
            self.server.shutdown()
            thread.join()


class HistoryTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.store = HistoryStore(Path(self.temporary.name) / "quota-history.sqlite3")
        self.key = hashlib.sha256(b"test-account").hexdigest()

    def tearDown(self):
        self.temporary.cleanup()

    def record(self, used, now, reset=2000, unlimited=False):
        self.store.record(self.key, quota(used, now, reset, unlimited=unlimited))

    def rows(self):
        return self.store.query(self.key, now=100000)["windows"][0]["samples"]

    def test_delete_all_dates_including_hidden_windows_and_archived_accounts(self):
        weekly = metric("window-10080", "7 day window", 15, 10000)
        monthly = metric("window-43200", "30 day window", 30, 10000)
        self.store.record(self.key, snapshot("codex", "Test", "plus", [weekly, monthly], "Test", 1000))
        self.store.record(self.key, snapshot("codex", "Test", "prolite", [weekly], "Test", 2000))
        self.assertEqual(len(self.store.query(self.key, seconds=60, now=2010)["windows"]), 1)
        counts = dict(windowCount=2, sampleCount=3)
        self.assertEqual(self.store.account_counts(self.key), counts)
        self.assertEqual(self.store.delete_account_history(self.key), counts)
        self.assertEqual(self.store.delete_account_history(self.key), dict(windowCount=0, sampleCount=0))
        restarted = HistoryStore(self.store.path)
        self.assertEqual(restarted.accounts(), [])
        self.assertEqual(restarted.query(self.key)["windows"], [])
        self.assertEqual(restarted.stats()["sampleCount"], 0)
        with restarted.connect() as db:
            self.assertEqual(db.execute("SELECT * FROM reported_windows").fetchall(), [])
            self.assertEqual(db.execute("SELECT * FROM accounts").fetchall(), [])
            self.assertEqual(db.execute("PRAGMA foreign_key_check").fetchall(), [])

    def test_delete_rolls_back_all_tables_on_failure(self):
        self.record(20, 1000)
        with self.store.connect() as db:
            db.execute("""CREATE TRIGGER fail_delete BEFORE DELETE ON accounts
                          BEGIN SELECT RAISE(ABORT, 'test failure'); END""")
        with self.assertRaises(sqlite3.IntegrityError):
            self.store.delete_account_history(self.key)
        self.assertEqual(self.store.account_counts(self.key), dict(windowCount=1, sampleCount=1))
        self.assertEqual(len(self.store.query(self.key, configured=True)["windows"]), 1)

    def test_records_every_successful_poll_including_unchanged_quota_and_restart(self):
        self.record(20, 1000)
        self.record(20, 1060)
        self.record(20, 1120)
        self.assertEqual(self.store.stats()["sampleCount"], 3)
        self.assertEqual([row["sampled_at"] for row in self.rows()], [1000, 1060, 1120])
        self.assertEqual([row["used"] for row in self.rows()], [2000, 2000, 2000])
        self.record(20.01, 1180)
        self.record(20.01, 1180)
        self.assertEqual(self.store.stats()["sampleCount"], 4)
        restarted = HistoryStore(self.store.path)
        restarted.record(self.key, quota(20.01, 1240))
        self.assertEqual(restarted.stats()["sampleCount"], 5)

    def test_recovery_and_schedule_require_confirmation(self):
        self.record(80, 1000)
        self.record(10, 2010, 4000)
        self.assertEqual(len(self.rows()), 1)
        self.record(11, 2020, 4000)
        self.assertEqual([row["event"] for row in self.rows()], ["initial", "reset", "sample"])

    def test_transient_recovery_is_hidden_and_next_poll_confirms_real_recovery(self):
        self.record(70, 1000)
        self.record(20, 1100)
        self.record(70, 1110)
        self.assertEqual([row["used"] for row in self.rows()], [7000, 7000])
        self.record(30, 1200)
        self.record(30, 1210)
        self.assertEqual(self.store.stats()["sampleCount"], 5)
        self.assertEqual(self.rows()[-1]["used"], 3000)

    def test_transient_terminal_exhaustion_is_hidden_real_exhaustion_confirmed(self):
        self.record(20, 1000)
        self.record(100, 1100)
        self.assertEqual(len(self.rows()), 1)
        self.record(20, 1110)
        self.assertEqual([row["used"] for row in self.rows()], [2000, 2000])
        self.record(100, 1200)
        self.record(100, 1210)
        self.assertEqual([row["used"] for row in self.rows()][-2:], [10000, 10000])

    def test_rolling_deadline_and_nil_activation_are_not_resets(self):
        self.record(20, 1000, None)
        self.record(20, 1100, 3000)
        self.record(20, 1110, 3000)
        self.record(21, 2000, 3890)
        self.record(21, 2010, 3900)
        self.assertNotIn("reset", [row["event"] for row in self.rows()])

    def test_deadline_disappearing_after_expiry_is_reset(self):
        self.record(20, 1000)
        self.record(20, 2100, None)
        self.record(20, 2110, None)
        self.assertEqual(self.rows()[1]["event"], "reset")

    def test_range_has_preceding_balance_and_reset_context(self):
        self.record(80, 1000)
        self.record(10, 2010, 4000)
        self.record(11, 2020, 4000)
        result = self.store.query(self.key, seconds=20, now=2025)["windows"][0]["samples"]
        self.assertEqual(result[0]["event"], "carry")
        self.assertEqual(result[0]["recorded_at"], 1000)
        self.assertEqual(result[1]["event"], "reset")

    def test_unlimited_and_removed_dynamic_windows_retained(self):
        self.record(0, 1000, unlimited=True)
        self.record(0, 1010, unlimited=False)
        self.assertEqual(len(self.rows()), 2)
        self.store.record(self.key, snapshot("codex", "Renamed", "pro", [metric("new-window", "New", 10)], "Test", 1020))
        self.assertEqual(len(self.store.query(self.key)["windows"]), 2)
        self.assertEqual(self.store.accounts()[0]["label"], "Renamed")

    def test_downsampling_keeps_extremes_endpoints_and_resets(self):
        rows = [dict(sampled_at=i, used=5000, event="sample") for i in range(1000)]
        rows[111]["used"] = 0
        rows[112]["used"] = 10000
        rows[500]["event"] = "reset"
        sampled = downsample(rows)
        self.assertLess(len(sampled), 400)
        for index in (0, 111, 112, 499, 500, 999):
            self.assertIn(rows[index], sampled)

    def test_latest_successful_window_report_survives_restart_and_archives_keep_history(self):
        five_hour = metric("window-300", "5 hour window", 30, 10000)
        monthly = metric("window-43200", "30 day window", 30, 10000)
        self.store.record(self.key, snapshot("codex", "Test", "plus", [five_hour, monthly], "Test", 1000))
        self.assertEqual(len(self.store.query(self.key, configured=True, now=1100)["windows"]), 2)
        self.store.record(self.key, snapshot("codex", "Test", "prolite", [], "Test", 1200))
        restarted = HistoryStore(self.store.path)
        self.assertEqual(restarted.query(self.key, configured=True, now=1300)["windows"], [])
        archived = restarted.query(self.key, now=1300)["windows"]
        self.assertEqual([row["metricKey"] for row in archived], ["window-300"])
        self.assertFalse(archived[0]["isCurrent"])
        self.assertEqual(archived[0]["samples"][-1]["sampled_at"], 1000)
        self.assertEqual(restarted.stats()["sampleCount"], 2)

    def test_history_smooths_real_gaps_and_excludes_carries_from_the_sample_count(self):
        self.record(20, 1000, 20000)
        self.record(30, 4600, 20000)
        window = self.store.query(self.key, seconds=3800, now=5000, configured=True)["windows"][0]
        self.assertEqual(window["sampleCount"], 1)
        self.assertEqual([row["sampled_at"] for row in window["samples"]], [1200, 4300, 4600, 5000])
        self.assertEqual([row["recorded_at"] for row in window["samples"] if row["event"] == "carry"], [1000, 1000, 4600])
        self.assertTrue(window["samples"][1]["gap"])
        self.assertTrue(window["samples"][-1]["tail"])

    def test_concurrent_writes_are_serialized_by_sqlite(self):
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(lambda index: self.store.record(str(index), quota(now=1000)), range(12)))
        self.assertEqual(self.store.stats()["sampleCount"], 12)


if __name__ == "__main__":
    unittest.main()
