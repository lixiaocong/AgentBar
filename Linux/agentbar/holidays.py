"""按公告年份缓存公共日历。日期是本地自然日，True 休息，False 调休上班。"""
from datetime import date
from http.client import HTTPException
import json
from pathlib import Path
import re
import threading
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

NAGER = "https://nagerholidays.com/api/v4/"
CHINA = "https://raw.githubusercontent.com/NateScarlet/holiday-cn/master/{}.json"
US = "https://www.opm.gov/policy-data-oversight/pay-leave/federal-holidays/holidays.ics"
MAX_BYTES = 1024 * 1024


def download(url):
    request = Request(url, headers={"User-Agent": "AgentBar/1.0",
                                    "Accept": "text/calendar" if url == US else "application/json"})
    with urlopen(request, timeout=10) as response:
        data = response.read(MAX_BYTES + 1)
        if response.status != 200 or not data or len(data) > MAX_BYTES:
            raise ValueError("Invalid calendar response")
        return data


def parse_countries(data):
    countries = {}
    for row in json.loads(data):
        code, name = row["countryCode"], row["name"]
        if re.fullmatch("[A-Z]{2}", code) and isinstance(name, str) and name:
            countries[code] = name
    if not countries:
        raise ValueError("Missing country list")
    return countries


def parse_days(data, country, year):
    days = {}
    if country == "US":
        text = data.decode("utf-8").replace("\r\n", "\n")
        if "END:VCALENDAR" not in text:
            raise ValueError("Incomplete OPM calendar")
        # OPM 的 DTSTART 已是实际补休日。就职日仅适用于华盛顿特区等地。
        for event in text.split("BEGIN:VEVENT")[1:]:
            if "SUMMARY:Inauguration Day" in event:
                continue
            match = re.search(r"^DTSTART(?:;VALUE=DATE)?:(\d{4})(\d{2})(\d{2})$", event, re.M)
            if not match or "END:VEVENT" not in event:
                raise ValueError("Invalid OPM event")
            days[date(*map(int, match.groups())).isoformat()] = True
        if not days:
            raise ValueError("Missing OPM events")
        return days

    source = json.loads(data)
    if country == "CN":
        # 元旦安排可能涉及上一年的 12 月，不能只保留文件名对应的年份。
        if source["year"] != year or not source["days"]:
            raise ValueError("Missing holiday notice")
        for row in source["days"]:
            day = date.fromisoformat(row["date"])
            if (day.year != year and (day.year, day.month) != (year - 1, 12)) or not isinstance(row["isOffDay"], bool):
                raise ValueError("Invalid holiday notice")
            days[day.isoformat()] = row["isOffDay"]
    else:
        if not isinstance(source, list) or not source:
            raise ValueError("Missing holiday calendar")
        for row in source:
            day = date.fromisoformat(row["date"])
            if (row["countryCode"] != country or day.year != year or not isinstance(row["nationalHoliday"], bool)
                    or not isinstance(row["holidayTypes"], list)):
                raise ValueError("Invalid country calendar")
            if row["nationalHoliday"] and "Public" in row["holidayTypes"]:
                days[day.isoformat()] = True
    return days


class HolidayStore:
    def __init__(self, directory, fetch=download):
        self.directory = Path(directory)
        self.fetch = fetch
        self._locks = {}
        self._retry_after = {}

    def _cached(self, key, url, parse):
        path = self.directory / (key + ".json")
        # 请求只在同一份日历上串行，避免多标签重复下载，不阻塞账户采样。
        with self._locks.setdefault(key, threading.Lock()):
            now = time.time()
            try:
                cached = json.loads(path.read_text())
                if not isinstance(cached, dict):
                    raise ValueError("Invalid cache")
                if 0 <= now - path.stat().st_mtime < 86400:
                    return cached, False
            except (OSError, ValueError):
                cached = None
            if now < self._retry_after.get(key, 0):
                return cached, True
            try:
                value = parse(self.fetch(url))
            except (OSError, HTTPException, ValueError, TypeError, KeyError) as error:
                # 明年公告未发布或上游异常时，保留上次成功的数据。
                self._retry_after[key] = now + (86400 if isinstance(error, HTTPError) and error.code == 404 else 3600)
                return cached, True
            try:
                self.directory.mkdir(parents=True, exist_ok=True)
                temp = path.with_suffix(".tmp")
                temp.write_text(json.dumps(value))
                temp.replace(path)
            except OSError:
                pass
            return value, False

    def countries(self):
        countries, stale = self._cached("countries", NAGER + "Countries/Available", parse_countries)
        return {"countries": {"CN": "China", "US": "United States", **(countries or {})}, "stale": stale}

    def refresh_cached(self, stop):
        # 日历只影响显示。即使没有浏览器在线，也在采样线程之外维护已缓存地区的跨年数据。
        while not stop.is_set():
            regions = {path.stem[:2] for path in self.directory.glob("*.json")
                       if re.fullmatch(r"US|[A-Z]{2}-[0-9]{4}", path.stem)}
            year = date.today().year
            for country in sorted(regions):
                for target in (year, year + 1, year - 1):
                    if stop.is_set():
                        return
                    self.calendar(country, target)
                    if country == "US":
                        break  # 一份 ICS 包含多个年份。
            # 缓存的有效期从下载成功时开始，与服务启动时间无关。
            stop.wait(3600)

    def calendar(self, country, year):
        if not re.fullmatch("[A-Z]{2}", country) or not 1970 <= year <= date.today().year + 2:
            raise ValueError("Invalid country or year")
        key = "%s-%d" % (country, year)
        if country == "US":
            key, url = "US", US
        elif country == "CN":
            url = CHINA.format(year)
        else:
            url = NAGER + "Holidays/%s/%d" % (country, year)
        days, stale = self._cached(key, url, lambda data: parse_days(data, country, year))
        if country == "US" and days:
            days = {day: True for day in days if day.startswith(str(year) + "-")} or None
        return {"days": days, "stale": stale}
