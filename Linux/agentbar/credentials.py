"""Identities and credentials from AgentBar's own provider sign-ins."""
from __future__ import annotations

import base64
import hashlib
import json
import math
import time
from dataclasses import dataclass, field, replace
from typing import Optional

from .models import PROVIDERS


class LoginError(Exception):
    """Only display messages safe to send to the browser."""


def account_key(provider, identity):
    # 沿用旧版历史键，同一个账户重新授权后继续写入原来的历史。
    return hashlib.sha256((provider + "::" + identity).encode()).hexdigest()


@dataclass(frozen=True)
class Credential:
    key: str
    provider: str
    label: str
    token: str = field(default="", repr=False)
    refresh_token: Optional[str] = field(default=None, repr=False)
    expires_at: Optional[float] = None
    enabled: bool = True
    account_id: Optional[str] = None
    subject: Optional[str] = None
    space_id: Optional[str] = None
    space_name: Optional[str] = None

    def public(self):
        return dict(key=self.key, provider=self.provider, label=self.label, space=self.space_name)

    def same_codex_account(self, other):
        if self.account_id != other.account_id:
            return False
        if self.space_id and other.space_id:
            if self.space_id.lower() != other.space_id.lower():
                return False
        elif self.space_name and other.space_name and self.space_name.lower() != other.space_name.lower():
            return False
        if self.subject and other.subject:
            return self.subject == other.subject
        return self.label.lower() == other.label.lower()


def jwt_claims(token):
    # 仅解析从固定的 OAuth 令牌端点拿到的响应，不接受浏览器提交的 ID token。
    try:
        payload = token.split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        return claims if isinstance(claims, dict) else {}
    except (ValueError, IndexError, TypeError, AttributeError):
        return {}


def first_text(data, *keys):
    for key in keys:
        value = data.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return None


def codex_space(auth):
    organizations = [org for org in auth.get("organizations") or [] if isinstance(org, dict)]
    selected = first_text(auth, "current_organization_id", "default_organization_id", "organization_id", "workspace_id")
    if not organizations:
        return selected, None

    def org_id(org):
        return first_text(org, "id", "organization_id", "workspace_id")

    organization = next((org for org in organizations if selected and org_id(org) == selected), None)
    if not organization:
        organization = next((org for flag in ("is_default", "is_personal") for org in organizations
                             if str(org.get(flag)).lower() in ("true", "1", "yes")), None)
    organization = organization or organizations[0]
    return org_id(organization), first_text(organization, "title", "name", "display_name", "workspace_name")


def token_fields(tokens, previous=None):
    access = first_text(tokens, "access_token")
    if not access:
        raise LoginError("授权服务没有返回有效的访问凭据，请重新登录。")
    refresh = first_text(tokens, "refresh_token") or (previous.refresh_token if previous else None)
    expiry = jwt_claims(access).get("exp")
    if tokens.get("expires_in") is not None:
        expiry = time.time() + float(tokens["expires_in"])
    if not isinstance(expiry, (int, float)) or not math.isfinite(expiry):
        expiry = None
    return dict(token=access, refresh_token=refresh, expires_at=expiry)


def codex_credential(tokens, previous=None):
    fields = token_fields(tokens, previous)
    if not fields["refresh_token"]:
        raise LoginError("Codex 没有返回可续期的登录凭据，请重新授权。")
    if previous and not tokens.get("id_token"):
        auth = jwt_claims(fields["token"]).get("https://api.openai.com/auth") or {}
        new_id = first_text(auth, "chatgpt_account_id")
        if new_id and new_id != previous.account_id:
            raise LoginError("续期返回了不同的 Codex 账户，请重新登录原账户。")
        return replace(previous, **fields)
    claims = jwt_claims(tokens.get("id_token"))
    auth = claims.get("https://api.openai.com/auth") or {}
    profile = claims.get("https://api.openai.com/profile") or {}
    account_id = first_text(auth, "chatgpt_account_id")
    email = first_text(claims, "email") or first_text(profile, "email")
    subject = first_text(claims, "sub")
    if not account_id or not (subject or email):
        raise LoginError("无法识别 ChatGPT 账户和工作区，请重新登录。")
    space_id, space_name = codex_space(auth)
    key = account_key("codex", account_id + ":" + (subject or email))
    credential = Credential(key, "codex", email or first_text(claims, "name") or "Codex",
                            account_id=account_id, subject=subject, space_id=space_id, space_name=space_name, **fields)
    if previous:
        if not previous.same_codex_account(credential):
            raise LoginError("续期返回了不同的 Codex 账户或工作区，请重新登录原账户。")
        return replace(credential, key=previous.key, space_id=space_id or previous.space_id,
                       space_name=space_name or previous.space_name)
    return credential


def profile_credential(provider, tokens, profile):
    if provider == "githubCopilot":
        login = first_text(profile, "login")
        identity = str(profile["id"]) if profile.get("id") else login
        label = "@" + login if login else None
    elif provider == "gemini":
        label = first_text(profile, "email", "name")
        identity = first_text(profile, "id", "email")
    elif provider == "claude":
        account = profile.get("account") or {}
        email = first_text(account, "email_address", "emailAddress", "email") or first_text(
            profile, "email_address", "emailAddress", "email")
        identity = first_text(account, "uuid", "id") or first_text(profile, "account_uuid", "accountUuid") or email
        label = email or first_text(account, "display_name", "displayName", "name")
    else:
        raise LoginError("不支持这个服务。")
    if not identity:
        raise LoginError("无法确认授权的账户，请重新登录。")
    return Credential(account_key(provider, identity), provider, label or PROVIDERS[provider],
                      subject=identity, **token_fields(tokens))
