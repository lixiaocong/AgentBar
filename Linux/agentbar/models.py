"""JSON models matching AgentBarCore's quota snapshots."""
import math
import re
import time
from datetime import datetime, timezone


PROVIDERS = {
    "codex": "Codex", "githubCopilot": "GitHub Copilot", "gemini": "Gemini",
    "claude": "Claude", "zai": "Z.ai", "junie": "Junie",
}


def timestamp(value):
    if value is None:
        return None
    if isinstance(value, (int, float)):
        return value / 1000 if value > 10_000_000_000 else value
    if isinstance(value, str):
        try:
            numeric = float(value)
            if math.isfinite(numeric):
                return timestamp(numeric)
        except ValueError:
            pass
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return (parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)).timestamp()
    except (ValueError, TypeError):
        return None


def rounded(value):
    return math.floor(value + 0.5)


def window_duration(key, title):
    trailing = re.search(r"(?:^|-)window-(\d+)$", key.lower())
    if trailing and int(trailing[1]) > 0:
        return int(trailing[1]) * 60
    normalized = key.lower().replace("-", "_")
    if "five_hour" in normalized:
        return 5 * 3600
    if "seven_day" in normalized:
        return 7 * 86400
    units = dict(second=1, minute=60, hour=3600, day=86400, week=604800, month=2592000)
    short = {unit[0]: seconds for unit, seconds in units.items() if unit != "month"}
    tokens = re.findall(r"[^\W_]+(?:\.[^\W_]+)*", title.lower())
    for index, token in enumerate(tokens):
        if index + 1 < len(tokens) and re.fullmatch(r"\d+(?:\.\d+)?", token):
            unit = units.get(tokens[index + 1].rstrip("s"))
            if unit and float(token) > 0:
                return float(token) * unit
        compact = re.fullmatch(r"(\d+(?:\.\d+)?)([smhdw])", token)
        if compact:
            return float(compact[1]) * short[compact[2]]
    if "weekly" in title.lower():
        return 604800
    if "monthly" in title.lower() or "/ month" in title.lower():
        return 2592000
    return None


def is_gpt_reserve(title):
    return re.findall(r"[^\W_]+", title.lower())[:2] == ["gpt", "reserve"]


def hidden_codex_window(key, title, plan):
    duration = window_duration(key, title)
    plan_words = re.findall(r"[^\W_]+", (plan or "").lower())
    return ((duration == 7 * 86400 and is_gpt_reserve(title)) or
            (duration == 30 * 86400 and any(word in ("pro", "prolite") for word in plan_words)))


def metric(key, title, used, reset=None, used_label=None, remaining_label=None, unlimited=False):
    used = float(used)
    if not math.isfinite(used):
        raise ValueError("Invalid quota percentage")
    used = max(0, min(100, used))
    return dict(id=key, title=title, usedPercent=used, remainingPercent=100 - used,
                usedLabel="Unlimited" if unlimited else used_label or "%s%% used" % rounded(used),
                remainingLabel="Unlimited" if unlimited else remaining_label or "%s%% left" % rounded(100 - used),
                resetsAt=timestamp(reset), isUnlimited=unlimited,
                participatesInOverallQuotaStatus=not is_gpt_reserve(title))


def snapshot(provider, label, plan, metrics, source, now=None, space=None, reset_credits=None):
    if provider == "codex" and metrics:
        metrics = [row for row in metrics if not hidden_codex_window(row["id"], row["title"], plan)]
        if not metrics:
            source = "No active Codex quota windows"
    return dict(provider=provider, accountLabel=label, planType=plan, metrics=metrics,
                sourceSummary=source, updatedAt=time.time() if now is None else now,
                spaceLabel=space, resetCredits=reset_credits)
