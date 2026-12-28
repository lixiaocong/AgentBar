from datetime import date
import json
import os
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from agentbar.holidays import HolidayStore, parse_days, US
from agentbar.server import Server


def china(year):
    return json.dumps({"year": year, "days": [
        {"date": "%d-12-31" % (year - 1), "isOffDay": True},
        {"date": "%d-01-01" % year, "isOffDay": True},
        {"date": "%d-01-04" % year, "isOffDay": False},
    ]}).encode()


class HolidayTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.fetch = Mock()
        self.store = HolidayStore(self.directory, self.fetch)

    def test_calendar_endpoints_require_login_and_validate_parameters_before_fetch(self):
        server = Server(("127.0.0.1", 0), None, "test-access-key")
        server.holidays = self.store
        self.addCleanup(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        base = "http://127.0.0.1:%d/api/holidays" % server.server_port
        auth = {"Cookie": "agentbar_session=" + server.session()}
        for path, headers, code in [("/countries", {}, 401), ("?country=CN&year=2026", {}, 401),
                                    ("?country=../CN&year=2026", auth, 400), ("?country=US", auth, 400)]:
            with self.assertRaises(HTTPError) as error:
                urlopen(Request(base + path, headers=headers), timeout=3)
            self.assertEqual(error.exception.code, code)
        self.fetch.assert_not_called()
        self.fetch.return_value = china(2026)
        with urlopen(Request(base + "?country=CN&year=2026", headers=auth), timeout=3) as response:
            self.assertEqual(json.load(response)["days"]["2026-01-04"], False)

    def test_workdays_cross_year_and_persistent_cache(self):
        self.fetch.return_value = china(2026)
        expected = {"days": {"2025-12-31": True, "2026-01-01": True, "2026-01-04": False}, "stale": False}
        self.assertEqual(self.store.calendar("CN", 2026), expected)
        self.assertEqual(HolidayStore(self.directory, self.fetch).calendar("CN", 2026), expected)
        self.assertEqual(self.fetch.call_count, 1)

    def test_offline_and_bad_updates_keep_the_last_valid_calendar(self):
        self.fetch.return_value = china(2026)
        days = self.store.calendar("CN", 2026)["days"]
        path = self.directory / "CN-2026.json"
        os.utime(path, (time.time() - 90000,) * 2)
        for bad in [OSError("offline"), b"{}", china(2025), china(2026).replace(b"true", b"1")]:
            store = HolidayStore(self.directory, Mock(side_effect=[bad]))
            self.assertEqual(store.calendar("CN", 2026), {"days": days, "stale": True})
        self.fetch.return_value = china(2026).replace(b"01-04", b"01-05")
        self.assertIn("2026-01-05", self.store.calendar("CN", 2026)["days"])

    def test_unpublished_notices_are_retried_and_never_stored_as_empty(self):
        self.fetch.side_effect = [OSError("not published"), china(2026)]
        self.assertIsNone(self.store.calendar("CN", 2026)["days"])
        self.assertIsNone(self.store.calendar("CN", 2026)["days"])
        self.assertEqual(self.fetch.call_count, 1)
        self.assertFalse(list(self.directory.iterdir()))
        with patch("agentbar.holidays.time.time", return_value=time.time() + 86401):
            self.assertTrue(self.store.calendar("CN", 2026)["days"])

    def test_background_refresh_only_warms_cached_regions_without_a_browser(self):
        year = date.today().year
        self.fetch.side_effect = lambda url: china(int(url.rsplit("/", 1)[1][:4]))
        self.store.calendar("CN", year)
        stop = Mock()
        stop.is_set.return_value = False
        stop.wait.side_effect = lambda _: setattr(stop.is_set, "return_value", True)
        self.store.refresh_cached(stop)
        self.assertEqual(self.fetch.call_count, 3)
        self.assertEqual({path.stem for path in self.directory.iterdir()},
                         {"CN-%d" % y for y in (year - 1, year, year + 1)})

    def test_opm_observed_days_share_one_calendar_across_years(self):
        events = ["BEGIN:VEVENT\r\nDTSTART;VALUE=DATE:%s\r\nSUMMARY:%s\r\nEND:VEVENT" % pair for pair in [
            ("20260703", "Independence Day"), ("20250704", "Independence Day"), ("20250120", "Inauguration Day")]]
        self.fetch.return_value = ("BEGIN:VCALENDAR\r\n" + "\r\n".join(events) + "\r\nEND:VCALENDAR").encode()
        self.assertEqual(self.store.calendar("US", 2026)["days"], {"2026-07-03": True})
        self.assertEqual(self.store.calendar("US", 2025)["days"], {"2025-07-04": True})
        self.assertIsNone(self.store.calendar("US", 2024)["days"])
        self.fetch.assert_called_once_with(US)

    def test_only_national_public_days_and_supported_country_codes(self):
        self.fetch.return_value = b'[{"countryCode":"DE","name":"Germany"}]'
        self.assertEqual(set(self.store.countries()["countries"]), {"CN", "US", "DE"})
        data = json.dumps([dict(date=day, nationalHoliday=national, holidayTypes=kinds, countryCode="DE")
                           for day, national, kinds in [("2026-01-01", True, ["Public", "Bank"]),
                                                       ("2026-02-01", True, ["Bank"]),
                                                       ("2026-02-02", False, ["Public"])]])
        self.assertEqual(parse_days(data, "DE", 2026), {"2026-01-01": True})
        with self.assertRaises(ValueError):
            parse_days(data, "JP", 2026)
        for country, year in [("../CN", 2026), ("DE", 9999), ("1A", 2026)]:
            with self.assertRaises(ValueError):
                self.store.calendar(country, year)
        self.assertEqual(self.fetch.call_count, 1)
