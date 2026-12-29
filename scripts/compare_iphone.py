"""Compare visible search prices on a paired iPhone. Requires macOS and Xcode."""
import argparse
from decimal import Decimal
import json
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
CONFIG = Path.home() / "Library/Application Support/TimeWeaveRenewal/config.json"
XCRUN = "/usr/bin/xcrun"


class Stop(Exception):
    pass


def product(text):
    # Same single-line commands as ShoppingRequest, plus a bare product name.
    if not text.isprintable() or "://" in text:
        raise Stop("请输入单行商品名和规格，不能包含链接。")
    text = re.sub(r"^(?:请)?(?:帮我|给我)?(?:三家|全网)?比价(?:一下)?[\s：:，,]*",
                  "", text.strip()).strip("。！! ")
    if not 1 <= len(text) <= 80:
        raise Stop("请输入 1 至 80 字的商品名和规格。")
    return text


def searches(query):
    keyword = quote(query, safe="")
    params = json.dumps({"des": "productList", "keyWord": query, "from": "search", "category": "jump"},
                        ensure_ascii=False, separators=(",", ":"))
    return [
        ("淘宝", "com.taobao.taobao4iphone", "taobao://s.taobao.com?q=" + keyword),
        ("京东", "com.360buy.jdmobile", "openapp.jdmobile://virtual?params=" + quote(params, safe="")),
        ("拼多多", "com.xunmeng.pinduoduo",
         "pinduoduo://yangkeduo.com/search_result.html?search_key=" + keyword),
    ]


def device_id(value):
    if value is None:
        try:
            value = json.loads(CONFIG.read_bytes())["device"]
        except (OSError, ValueError, TypeError, KeyError):
            raise Stop("未找到已绑定的 iPhone。请用 --device 指定设备标识。") from None
    if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9-]*", value):
        raise Stop("请用 --device 指定 iPhone 的设备标识。")
    return value


def run(*args, timeout=18):
    # Never forward device logs, screenshots, OCR diagnostics or command arguments.
    try:
        return subprocess.run(args, capture_output=True, check=True, timeout=timeout).stdout
    except (OSError, subprocess.SubprocessError):
        raise Stop("命令执行失败或超时。") from None


def response(data):
    try:
        obj = json.loads(data)
    except ValueError:
        obj = None
    if not isinstance(obj, dict):
        raise Stop("无法解析命令结果。")
    return obj


def device(identifier, group, command, *args):
    raw = run(XCRUN, "devicectl", "device", group, command, "--device", identifier,
              "--timeout", "12", *args, "-q", "-j", "-")
    result = response(raw).get("result")
    if not isinstance(result, dict):
        raise Stop("未收到设备回执。")
    return result


def require_unlocked(identifier):
    state = device(identifier, "info", "lockState")
    if state.get("passcodeRequired") is not False or state.get("unlockedSinceBoot") is not True:
        raise Stop("无法确认手机已解锁，已停止。请解锁后重试。")


def installed(identifier):
    conn = device(identifier, "info", "details").get("connectionProperties")
    if (not isinstance(conn, dict) or conn.get("pairingState") != "paired"
            or conn.get("transportType") not in ("localNetwork", "wired")):
        raise Stop("请通过 USB 或同一 Wi-Fi 连接已配对的 iPhone。")
    require_unlocked(identifier)
    apps = device(identifier, "info", "apps", "--include-default-apps").get("apps")
    if not isinstance(apps, list):
        raise Stop("无法确认手机已安装的购物应用。")
    return {app["bundleIdentifier"] for app in apps if isinstance(app, dict)
            and isinstance(app.get("bundleIdentifier"), str)}


def compile_reader(executable):
    files = ("AssistantSession", "AssistantAction", "PageObservation", "ShoppingComparison", "ShoppingVision")
    sources = [ROOT / "TimeWeave/Core" / (name + ".swift") for name in files]
    try:
        run(XCRUN, "swiftc", *sources, ROOT / "scripts/ShoppingOCR.swift",
            "-o", executable, timeout=120)
    except Stop:
        raise Stop("无法编译本机价格识别工具，请检查 Xcode 与项目源码。") from None


def amount(value):
    return (isinstance(value, str) and re.fullmatch(r"[0-9]{1,8}(?:\.[0-9]{1,2})?", value)
            and Decimal(value) > 0)


def read_offer(executable, query, name, screenshot):
    result = response(run(executable, query, name, screenshot, timeout=50))
    price, terms, candidates = (result.get(key) for key in ("price", "terms", "candidates"))
    if (result.get("source") != name or (price != "" and not amount(price))
            or not isinstance(terms, str) or not terms.isprintable() or len(terms) > 60
            or not isinstance(candidates, list)):
        raise Stop("无法核对识别结果。")
    return dict(source=name, price=price, terms=terms,
                candidates=[value for value in candidates if amount(value)][:8])


def check_store(identifier, query, name, bundle, url, executable):
    require_unlocked(identifier)
    try:
        process = device(identifier, "process", "launch", "--payload-url", url, bundle).get("process")
        if not isinstance(process, dict) or not process:
            raise Stop("启动失败。")
    except Stop:
        return dict(source=name, price="", terms="未确认应用启动，已跳过。", candidates=[])

    time.sleep(4)
    require_unlocked(identifier)
    screenshot = executable.parent / "search.png"
    try:
        run(XCRUN, "devicectl", "device", "capture", "screenshot", "--device", identifier,
            "--destination", screenshot, "--timeout", "12", "-q")
        return read_offer(executable, query, name, screenshot)
    except Stop:
        return dict(source=name, price="", terms="未能截屏或识别报价。", candidates=[])
    finally:
        screenshot.unlink(missing_ok=True)


def compare(identifier, query):
    apps = installed(identifier)
    stores = searches(query)
    if not any(bundle in apps for _, bundle, _ in stores):
        raise Stop("手机未安装淘宝、京东或拼多多。")
    results = []
    with tempfile.TemporaryDirectory(prefix="timeweave-prices-") as folder:
        executable = Path(folder) / "ocr"
        compile_reader(executable)
        print("即将向已安装的购物应用发送搜索词并截屏。请保持手机解锁，期间不要切换应用。"
              "截图仅在本机识别，用完即删。", file=sys.stderr)
        for name, bundle, url in stores:
            if bundle not in apps:
                results.append(dict(source=name, price="", terms="未安装。", candidates=[]))
                continue
            print("正在核对" + name + "…", file=sys.stderr)
            results.append(check_store(identifier, query, name, bundle, url, executable))
    prices = {item["source"]: Decimal(item["price"]) for item in results if item["price"]}
    lowest = []
    if len(prices) >= 2:
        best = min(prices.values())
        lowest = [name for name, price in prices.items() if price == best]
    return dict(results=results, lowest=lowest)


def display(report):
    for item in report["results"]:
        price = "¥" + item["price"] if item["price"] else "未匹配"
        print(item["source"], price, item["terms"])
        if not item["price"] and item["candidates"]:
            print("  待核对的候选价（不排名）", "、".join("¥" + v for v in item["candidates"]))
    if report["lowest"]:
        print("已匹配报价中最低的是" + "、".join(report["lowest"]) + "。请核对规格和优惠条件，以结算页为准。")
    else:
        print("匹配报价不足两家，无法判断最低价。")


def main(argv=None):
    parser = argparse.ArgumentParser(description="在已配对并解锁的 iPhone 上依次搜索淘宝、京东和拼多多，比较可见报价。")
    parser.add_argument("query", nargs="+", help="例如「帮我比价 农夫山泉 550ml 24瓶」")
    parser.add_argument("--device", help="iPhone 设备标识，默认使用时序每周续签绑定的设备")
    parser.add_argument("--json", action="store_true", help="输出 JSON 格式的报价与最低价平台")
    args = parser.parse_args(argv)
    try:
        query = product(" ".join(args.query))
        report = compare(device_id(args.device), query)
        if args.json:
            print(json.dumps(report, ensure_ascii=False))
        else:
            display(report)
        return 0
    except Stop as error:
        print(error, file=sys.stderr)
    except OSError:
        print("无法读写本机临时文件。", file=sys.stderr)
    except KeyboardInterrupt:
        print("比价已取消。", file=sys.stderr)
        return 130
    return 1


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    sys.exit(main())
