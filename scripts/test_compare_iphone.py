"""Only simulated device and Vision responses. Never contact an iPhone."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

import compare_iphone as cli


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        config = Path(folder.name) / "config.json"
        config.write_text('{"device":"test-device","other":"SENSITIVE"}')
        self.config = config
        self.mock(cli, "CONFIG", config)
        self.mock(cli.subprocess, "run", self.simulate)
        self.mock(cli.time, "sleep", lambda seconds: self.assertEqual(seconds, 4))
        self.connection = {"pairingState": "paired", "transportType": "localNetwork"}
        self.apps = ["com.taobao.taobao4iphone", "com.360buy.jdmobile", "com.xunmeng.pinduoduo"]
        self.prices = {"淘宝": "19.90", "京东": "9.9", "拼多多": ""}
        self.calls = []
        self.target = "test-device"
        self.reader = None
        self.locks = 0
        self.lock_at = None
        self.fail_at = None
        self.missing_process = False
        self.extra = {}
        self.searches = []
        self.captures = 0

    def mock(self, obj, name, value):
        mock = patch.object(obj, name, value)
        mock.start()
        self.addCleanup(mock.stop)

    def simulate(self, args, *, capture_output, check, timeout):
        self.assertTrue(capture_output and check)
        self.calls.append(args)

        def reply(value):
            return subprocess.CompletedProcess(args, 0, json.dumps(value).encode(), b"SENSITIVE")

        if args[:2] == (cli.XCRUN, "swiftc"):
            self.assertEqual([path.name for path in args[2:-2]], [
                "AssistantSession.swift", "AssistantAction.swift", "PageObservation.swift", "ShoppingComparison.swift",
                "ShoppingVision.swift", "ShoppingOCR.swift"])
            self.reader = args[-1]
            self.assertEqual(self.reader.parent.stat().st_mode & 0o077, 0)
            self.reader.touch()
            if self.fail_at == "compile":
                raise subprocess.CalledProcessError(1, "SENSITIVE")
            return reply(None)
        if args[0] == self.reader:
            _, query, name, image = args
            self.assertEqual(timeout, 50)
            self.assertEqual(query, "农夫山泉 550ml 24瓶")
            self.assertEqual(image.read_bytes(), b"SENSITIVE")
            if self.fail_at == "ocr":
                raise subprocess.TimeoutExpired("SENSITIVE", timeout)
            if self.fail_at == "interrupt":
                raise KeyboardInterrupt()
            data = dict(source=name, price=self.prices[name], terms="页面可见报价",
                        candidates=["0.01", "SENSITIVE", "4.999", "0", "-1"], raw="SENSITIVE")
            data.update(self.extra)
            return reply(data)

        self.assertEqual(args[:3], (cli.XCRUN, "devicectl", "device"))
        self.assertEqual(args[args.index("--device") + 1], self.target)
        self.assertEqual(args[args.index("--timeout") + 1], "12")
        group, command = args[3:5]
        self.assertIn("-q", args)
        if command != "screenshot":
            self.assertEqual(args[-2:], ("-j", "-"))
        if command == self.fail_at:
            raise subprocess.CalledProcessError(1, "SENSITIVE")
        if command == "details":
            result = {"connectionProperties": self.connection}
        elif command == "apps":
            self.assertIn("--include-default-apps", args)
            result = {"apps": [{"bundleIdentifier": app, "name": "SENSITIVE"} for app in self.apps]}
        elif command == "lockState":
            self.locks += 1
            result = {"passcodeRequired": self.locks == self.lock_at, "unlockedSinceBoot": True}
        elif command == "launch":
            self.assertEqual(group, "process")
            pos = args.index("--payload-url")
            self.searches.append((args[pos + 2], args[pos + 1]))
            result = {} if self.missing_process else {"process": {"processIdentifier": 42}}
        elif command == "screenshot":
            self.assertEqual(group, "capture")
            self.captures += 1
            image = args[args.index("--destination") + 1]
            self.assertEqual(image.parent, self.reader.parent)
            self.assertFalse(image.exists(), "previous screenshot must already be gone")
            image.write_bytes(b"SENSITIVE")
            if self.fail_at == "partial":
                raise subprocess.TimeoutExpired("SENSITIVE", timeout)
            return reply(None)
        else:
            self.fail("Unexpected command")
        return reply({"result": result})

    def invoke(self, *args, expected=0):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = cli.main(["帮我比价 农夫山泉 550ml 24瓶", *args])
        self.assertEqual(code, expected, err.getvalue())
        self.assertNotIn("SENSITIVE", out.getvalue() + err.getvalue())
        if self.reader:
            self.assertFalse(self.reader.parent.exists())
        return out.getvalue(), err.getvalue()

    def test_queries(self):
        self.assertEqual(cli.product("请帮我全网比价一下： 茶叶 500g！"), "茶叶 500g")
        self.assertEqual(cli.product("电池"), "电池")
        for query in ["", "帮我比价", "比价\n手机", "https://example.com", "a" * 81]:
            with self.assertRaises(cli.Stop):
                cli.product(query)
        query = 'A+B "& /#? 手机'
        taobao, jd, pdd = [urlsplit(url) for _, _, url in cli.searches(query)]
        self.assertEqual(taobao.scheme + "://" + taobao.netloc, "taobao://s.taobao.com")
        self.assertEqual(parse_qs(taobao.query), {"q": [query]})
        self.assertEqual(jd.scheme + "://" + jd.netloc, "openapp.jdmobile://virtual")
        self.assertEqual(json.loads(parse_qs(jd.query)["params"][0]), {
            "des": "productList", "keyWord": query, "from": "search", "category": "jump"})
        self.assertEqual(pdd.scheme + "://" + pdd.netloc + pdd.path,
                         "pinduoduo://yangkeduo.com/search_result.html")
        self.assertEqual(parse_qs(pdd.query), {"search_key": [query]})

    def test_wifi_ranks_only_matched_prices(self):
        out, err = self.invoke("--json")
        self.assertIn("不要切换应用", err)
        self.assertEqual([bundle for bundle, _ in self.searches], self.apps)
        self.assertEqual(self.captures, 3)
        report = json.loads(out)
        self.assertEqual(report["lowest"], ["京东"])
        self.assertEqual(report["results"][-1]["candidates"], ["0.01"])

    def test_usb_override_without_config_and_tie(self):
        self.connection["transportType"] = "wired"
        self.config.unlink()
        self.target = "override"
        self.apps.pop()
        self.prices["淘宝"] = "9.90"
        out, _ = self.invoke("--device", self.target)
        self.assertIn("淘宝、京东", out)
        self.assertIn("未安装", out)
        self.assertEqual(self.captures, 2)

    def test_missing_config(self):
        self.config.unlink()
        self.invoke(expected=1)
        self.assertFalse(self.calls)

    def test_unpaired_or_missing_apps(self):
        self.connection["pairingState"] = "unpaired"
        self.invoke(expected=1)
        self.connection["pairingState"] = "paired"
        self.apps.clear()
        self.invoke(expected=1)
        self.assertFalse(self.searches)

    def test_locked_on_arrival_or_after_launch(self):
        self.lock_at = 1
        self.invoke(expected=1)
        self.assertFalse(self.searches)
        self.lock_at = self.locks + 3
        self.invoke(expected=1)
        self.assertEqual(len(self.searches), 1)
        self.assertEqual(self.captures, 0)

    def test_no_launch_confirmation_no_screenshot(self):
        self.missing_process = True
        self.invoke()
        self.fail_at = "launch"
        self.invoke()
        self.assertEqual(self.captures, 0)

    def test_command_errors_and_temporary_file_cleanup(self):
        for failure in ("compile", "details", "apps", "lockState"):
            self.fail_at = failure
            self.invoke(expected=1)
        for failure in ("partial", "ocr"):
            self.fail_at = failure
            out, _ = self.invoke("--json")
            self.assertEqual(json.loads(out)["lowest"], [])
        self.fail_at = "interrupt"
        self.invoke(expected=130)

    def test_wrong_source_or_invalid_price_is_discarded(self):
        for extra in (dict(source="SENSITIVE"), dict(price="NaN"), dict(price="1.999"),
                      dict(price=1), dict(terms="SENSITIVE\n")):
            self.extra = extra
            out, _ = self.invoke("--json")
            self.assertTrue(all(not r["price"] for r in json.loads(out)["results"]))

    def test_single_match_never_claims_lowest(self):
        self.prices["京东"] = ""
        out, _ = self.invoke()
        self.assertIn("候选价", out)
        self.assertIn("匹配报价不足两家", out)
        self.assertNotIn("最低的是", out)


if __name__ == "__main__":
    unittest.main()
