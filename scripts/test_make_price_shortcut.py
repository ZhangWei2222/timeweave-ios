"""Offline checks of the encoded shortcut graph. No device or Apple ID needed."""

import json
from pathlib import Path
import plistlib
import re
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, quote, urlsplit

import make_price_shortcut as s


TEAM = "TEAMDEMO01"


def render(token, outputs):
    """Resolve a text field containing at most one trailing magic variable."""
    data = token["Value"]
    if "attachmentsByRange" not in data:
        return data["string"]
    prefix = data["string"][:-1]
    ref = data["attachmentsByRange"]["{%d, 1}" % (len(prefix.encode("utf-16-le")) // 2)]
    return prefix + outputs[ref["OutputUUID"]]


class PriceShortcutTests(unittest.TestCase):
    @staticmethod
    def graph(**options):
        return [(item["WFWorkflowActionIdentifier"].removeprefix(s.ACTIONS),
                 item["WFWorkflowActionParameters"])
                for item in s.workflow(TEAM, **options)["WFWorkflowActions"]]

    def setUp(self):
        self.items = self.graph()

    def test_shortcut_input_or_prompt(self):
        condition, given, otherwise, ask, end, trim = self.items[:6]
        self.assertEqual([x[0] for x in self.items[:6]],
                         ["conditional", "gettext", "conditional", "ask", "conditional", "text.replace"])
        self.assertEqual(condition[1]["WFInput"]["Variable"]["Value"], {"Type": "ExtensionInput"})
        self.assertEqual(condition[1]["WFCondition"], 100)
        self.assertEqual(given[1]["WFTextActionText"]["Value"]["attachmentsByRange"]["{0, 1}"],
                         {"Type": "ExtensionInput"})
        self.assertEqual(ask[1]["WFInputType"], "Text")
        self.assertFalse(ask[1]["WFAllowsMultilineText"])
        self.assertEqual(render(trim[1]["WFInput"], {end[1]["UUID"]: "商品"}), "商品")
        self.assertEqual(otherwise[1]["GroupingIdentifier"], condition[1]["GroupingIdentifier"])

    def assert_roundtrip(self, query, safe):
        outputs, opened = {}, []
        checked = 0
        for action, params in self.items:
            key = params.get("UUID")
            if key == self.items[4][1]["UUID"]:
                outputs[key] = query  # Result of the input / prompt branch
            elif action == "text.replace":
                source = render(params["WFInput"], outputs)
                pattern, replacement = params["WFReplaceTextFind"], params["WFReplaceTextReplace"]
                if params["WFReplaceTextRegularExpression"]:
                    pattern = pattern.replace(r"\z", r"\Z")
                    outputs[key] = re.sub(pattern, replacement, source)
                    if replacement == "VALID":
                        self.assertEqual(outputs[key], "VALID", source)
                        for unsafe in ["", "a&url=x", "ab%XY", "more://link", "x#abc", "a+b"]:
                            self.assertNotEqual(re.sub(pattern, replacement, unsafe), "VALID")
                else:
                    outputs[key] = source.replace(pattern, replacement)
            elif action == "conditional" and params.get("WFConditionalActionString") == "VALID":
                ref = params["WFInput"]["Variable"]["Value"]["OutputUUID"]
                self.assertEqual(params["WFCondition"], 4)
                self.assertEqual(outputs[ref], "VALID")
                checked += 1
            elif action == "dictionary":
                entries = params["WFItems"]["Value"]["WFDictionaryFieldValueItems"]
                outputs[key] = {render(e["WFKey"], outputs): render(e["WFValue"], outputs)
                                for e in entries}
            elif action == "detect.text":
                outputs[key] = json.dumps(outputs[params["WFInput"]["Value"]["OutputUUID"]],
                                          ensure_ascii=False)
            elif action == "urlencode":
                self.assertEqual(params["WFEncodeMode"], "Encode")
                outputs[key] = quote(render(params["WFInput"], outputs), safe=safe)
            elif action == "openurl":
                self.assertEqual(checked, 2)
                opened.append(urlsplit(render(params["WFInput"], outputs)))
        self.assertEqual([(u.scheme, u.netloc, u.path) for u in opened], [
            ("taobao", "s.taobao.com", ""), ("openapp.jdmobile", "virtual", ""),
            ("pinduoduo", "yangkeduo.com", "/search_result.html")])
        self.assertFalse(any(u.fragment for u in opened))
        taobao, jd, pdd = [parse_qs(u.query, strict_parsing=True) for u in opened]
        self.assertEqual(taobao, {"q": [query]})
        self.assertEqual(pdd, {"search_key": [query]})
        self.assertEqual(list(jd), ["params"])
        self.assertEqual(len(jd["params"]), 1)
        self.assertEqual(json.loads(jd["params"][0]), {
            "des": "productList", "keyWord": query, "from": "search", "category": "jump"})

    def test_encoded_urls_keep_one_query_and_json_string(self):
        # Shortcuts URL Encode can keep URL-query punctuation, particularly
        # colons and commas in JD's Dictionary. Also cover strict encoders.
        for safe in ("!$'()*+,/:;@-._~", ""):
            for query in ['农夫山泉 550ml 24瓶', '纸巾 3+1包 &优惠=1#赠品%20 "💡"\\n"}&url=other://test?x=2',
                          '茶饮 12罐/箱 @店铺 $20; 新款:A,B']:
                with self.subTest(safe=safe, query=query):
                    self.assert_roundtrip(query, safe)

    def test_capture_only_in_verified_application_and_deliver_locally(self):
        intent, args = self.items[-1]
        self.assertEqual(intent, "com.zhangwei2222.timeweave.CompareShoppingScreensIntent")
        self.assertEqual(args["AppIntentDescriptor"]["TeamIdentifier"], TEAM)
        self.assertEqual(render(args["query"], {self.items[5][1]["UUID"]: "铅笔"}), "铅笔")
        claim, request = self.items[6]
        self.assertEqual(claim, "com.zhangwei2222.timeweave.ShoppingTicketIntent")
        self.assertEqual(request["query"], args["query"])
        self.assertEqual(render(args["ticket"], {request["UUID"]: "opaque"}), "opaque")
        self.assertNotIn(request["UUID"], json.dumps(self.items[7:-1]))
        self.assertEqual(sum(a == "takescreenshot" for a, _ in self.items), 3)
        self.assertTrue(all(a in {"conditional", "gettext", "ask", "text.replace",
                                  "urlencode", "alert", "exit", "dictionary", "detect.text",
                                  "openurl", "delay", "getcurrentapp", "takescreenshot", claim}
                            for a, _ in self.items[:-1]))
        starts = [i for i, (action, _) in enumerate(self.items) if action == "openurl"]
        self.assertEqual(len(starts), 3)
        for index, (key, _, bundle, _) in zip(starts, s.STORES):
            ref = self.assert_capture(self.items, index + 1, bundle, 5)
            self.assertEqual(args[key]["Value"]["OutputUUID"], ref)

    def assert_capture(self, items, start, bundle, delay):
        block = items[start:start + 8]
        self.assertEqual([a for a, _ in block], [
            "delay", "getcurrentapp", "conditional", "takescreenshot",
            "conditional", "alert", "exit", "conditional"])
        wait, app, check, _, otherwise, alert, _, end = [p for _, p in block]
        self.assertEqual(wait["WFDelayTime"], delay)
        self.assertEqual(app["WFVisibleAppScope"], "Current")
        variable = check["WFInput"]["Variable"]["Value"]
        self.assertEqual(variable["OutputUUID"], app["UUID"])
        self.assertEqual(variable["Aggrandizements"][0]["PropertyName"], "Bundle Identifier")
        self.assertEqual(check["WFCondition"], 4)
        self.assertEqual(check["WFConditionalActionString"], bundle)
        self.assertEqual([x["WFControlFlowMode"] for x in (check, otherwise, end)], [0, 1, 2])
        self.assertEqual(len({x["GroupingIdentifier"] for x in (check, otherwise, end)}), 1)
        self.assertTrue(alert["WFAlertActionMessage"])
        return end["UUID"]

    def test_retry_only_recaptures_the_requested_platform_once(self):
        items = self.graph(retry_missing=True)
        inspect = s.BUNDLE + ".InspectShoppingPageIntent"
        self.assertNotIn(inspect, [action for action, _ in self.items])
        allowed = {a for a, _ in self.items} | {inspect, "getvariable"}
        self.assertEqual({a for a, _ in items}, allowed)
        self.assertEqual(sum(a == inspect for a, _ in items), 3)
        self.assertEqual(sum(a == "takescreenshot" for a, _ in items), 6)
        starts = [i for i, (a, _) in enumerate(items) if a == "openurl"]
        self.assertEqual(len(starts), 3)
        final = items[-1][1]
        self.assertEqual(items[-1][0], s.BUNDLE + "." + s.INTENT)
        self.assertEqual(render(final["ticket"], {items[6][1]["UUID"]: "token"}), "token")
        self.assertNotIn(items[6][1]["UUID"], json.dumps(items[7:-1]))

        for i, (key, name, bundle, _) in zip(starts, s.STORES):
            first = self.assert_capture(items, i + 1, bundle, 5)
            self.assertEqual(items[i + 9][0], inspect)
            probe = items[i + 9][1]
            self.assertEqual(probe["query"], final["query"])
            self.assertEqual(probe["source"], s.text(name))
            self.assertEqual(probe["image"]["Value"]["OutputUUID"], first)
            self.assertEqual(probe["AppIntentDescriptor"], {
                "BundleIdentifier": s.BUNDLE, "Name": "时序", "TeamIdentifier": TEAM,
                "AppIntentIdentifier": "InspectShoppingPageIntent"})
            self.assertEqual(items[i + 10][0], "conditional")
            check = items[i + 10][1]
            self.assertEqual(check["WFInput"]["Variable"]["Value"]["OutputUUID"], probe["UUID"])
            self.assertEqual(check["WFCondition"], 4)
            self.assertEqual(check["WFConditionalActionString"], "retry")
            self.assertNotEqual(self.assert_capture(items, i + 11, bundle, 3), first)
            fallback, original, end = items[i + 19:i + 22]
            self.assertEqual([fallback[0], original[0], end[0]], ["conditional", "getvariable", "conditional"])
            group = (check, fallback[1], end[1])
            self.assertEqual([x["WFControlFlowMode"] for x in group], [0, 1, 2])
            self.assertEqual(len({x["GroupingIdentifier"] for x in group}), 1)
            self.assertEqual(original[1]["WFVariable"], probe["image"])
            self.assertEqual(final[key]["Value"]["OutputUUID"], end[1]["UUID"])

    @patch("make_price_shortcut.subprocess.run")
    def test_sign_uses_shortcut_suffix_and_no_embedded_real_team(self, run):
        def simulate(cmd, check):
            self.assertTrue(check)
            self.assertEqual(cmd[:4], ["/usr/bin/shortcuts", "sign", "--mode", "anyone"])
            source, signed = Path(cmd[5]), Path(cmd[7])
            self.assertEqual(source.name, "时序比价.shortcut")
            self.assertEqual(signed.suffix, ".shortcut")
            self.assertEqual(plistlib.loads(source.read_bytes())["WFWorkflowName"], "时序比价")
            signed.write_bytes(b"signed")
        run.side_effect = simulate
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "时序比价.shortcut"
            with self.assertRaises(ValueError):
                s.sign("../bad", output)
            s.sign(TEAM, output)
            self.assertEqual(output.read_bytes(), b"signed")
            self.assertEqual(list(output.parent.iterdir()), [output])
            run.assert_called_once()


if __name__ == "__main__":
    unittest.main()
