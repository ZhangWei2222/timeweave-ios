"""Weekly wireless renewal of one pinned TimeWeave build on a paired iPhone."""
import argparse
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from contextlib import contextmanager

ROOT = Path.home() / "Library/Application Support/TimeWeaveRenewal"
LABEL = "com.timeweave.weekly-renewal"
PLIST = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
PROFILES = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
BUNDLE = "com.zhangwei2222.timeweave"
DATA = "Library/Application Support/TimeWeave"
DOMAIN = ["--domain-type", "appDataContainer", "--domain-identifier", BUNDLE]
ZONE = dt.timezone(dt.timedelta(hours=8))
SLOTS = [(6, 14), (6, 20), (0, 10)]  # launchd: Sunday = 0. Later slots retry failures only.


class Stop(Exception):
    pass


def require(ok, message):
    if not ok:
        raise Stop(message)


def write(path, data):
    tmp = path.with_suffix(".new")
    tmp.write_bytes(data)
    tmp.replace(path)


def save(name, value):
    write(ROOT / name, json.dumps(value, ensure_ascii=False, indent=2).encode())


def run(*args, timeout=60, **kwargs):
    return subprocess.run(args, check=True, timeout=timeout, stderr=kwargs.pop("stderr", subprocess.PIPE),
                          stdout=kwargs.pop("stdout", subprocess.PIPE), **kwargs).stdout


def device(config, *args):
    try:
        raw = run("/usr/bin/xcrun", "devicectl", "device", *args,
                  "--device", config["device"], "--timeout", "90", "-q", "-j", "-", timeout=110)
        return json.loads(raw)["result"]
    except subprocess.SubprocessError as error:
        raise Stop("真机操作失败（%s）。请确认连接、解锁、配对和开发者模式。" %
                   " ".join(args[:2])) from error


def installed(config):
    apps = device(config, "info", "apps", "--bundle-id", BUNDLE)["apps"]
    require(len(apps) == 1 and apps[0]["bundleIdentifier"] == BUNDLE and
            apps[0]["builtByDeveloper"] and apps[0]["containerAccessible"] and
            apps[0]["bundleVersion"] == config["build"] and apps[0]["version"] == config["version"],
            "手机上的时序缺失、版本已变或无法备份，请重新绑定稳定版本。")
    return apps[0]["url"]


def check_device(config, allow_usb=False):
    require(installed(config) == config["url"], "时序已被其他安装替换，请核对版本并重新绑定。")
    info = device(config, "info", "details")
    allowed = ("localNetwork", "wired") if allow_usb else ("localNetwork",)
    require(info["connectionProperties"].get("transportType") in allowed and
            info["deviceProperties"].get("developerModeStatus") == "enabled",
            "请确认手机已通过 USB 或 Wi-Fi 连接，且开发者模式开启。" if allow_usb else
            "请确认手机已无线连接，且开发者模式开启。")


def profile(path):
    return plistlib.loads(run("/usr/bin/security", "cms", "-D", "-i", path))


def restore_profiles(held):
    for path in held.glob("*.mobileprovision"):
        dest = PROFILES / path.name
        if not dest.exists():
            path.rename(dest)
        elif dest.read_bytes() == path.read_bytes():
            path.unlink()


def inspect_app(app, udid):
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    ent = plistlib.loads(run("/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", app))
    info = plistlib.loads((app / "Info.plist").read_bytes())
    p = profile(app / "embedded.mobileprovision")
    team = ent["com.apple.developer.team-identifier"]
    require(info["CFBundleIdentifier"] == BUNDLE and p.get("LocalProvision") and
            udid in p["ProvisionedDevices"] and p["TeamIdentifier"] == [team] and
            ent["application-identifier"] == p["Entitlements"]["application-identifier"] ==
            team + "." + BUNDLE, "签名、应用标识或目标手机不匹配。")
    return dict(device=udid, team=team, build=info["CFBundleVersion"],
                version=info["CFBundleShortVersionString"],
                expires=int(p["ExpirationDate"].replace(tzinfo=dt.timezone.utc).timestamp()))


@contextmanager
def request_new_profile(config):
    # Temporarily set aside only this app's eligible cached profiles. Never revoke one.
    held = ROOT / "profiles"
    held.mkdir(exist_ok=True)
    restore_profiles(held)
    try:
        for path in PROFILES.glob("*.mobileprovision"):
            p = profile(path)
            if (p.get("LocalProvision") and config["device"] in p.get("ProvisionedDevices", [])
                    and p["Entitlements"]["application-identifier"] == config["team"] + "." + BUNDLE):
                target = held / path.name
                require(not target.exists(), "发现未还原的签名缓存，请检查 profiles。")
                path.rename(target)
        yield
    finally:
        restore_profiles(held)


def build(config, work, source=None):
    with request_new_profile(config), (ROOT / "build.log").open("wb") as log:
        run("/usr/bin/xcodebuild", "-project", "TimeWeave.xcodeproj", "-scheme", "TimeWeave",
            "-configuration", "Release", "-destination", "generic/platform=iOS",
            "-allowProvisioningUpdates", "-derivedDataPath", work / "build",
            "DEVELOPMENT_TEAM=" + config["team"], "CURRENT_PROJECT_VERSION=" + config["build"],
            "CODE_SIGN_STYLE=Automatic", "build", cwd=source or ROOT / "source", stdout=log,
            stderr=subprocess.STDOUT, timeout=600)
    app = work / "build/Build/Products/Release-iphoneos/TimeWeave.app"
    new = inspect_app(app, config["device"])
    require(all(new[k] == config[k] for k in ("team", "build", "version")), "候选安装包与稳定版不匹配。")
    return app, new["expires"]


def manifest(config):
    files = device(config, "info", "files", *DOMAIN, "--subdirectory", DATA)["files"]
    result = {}
    for item in files:
        require(not item["resources"]["isSymbolicLink"], "数据目录有符号链接，停止安装。")
        if not item["resources"]["isDirectory"]:
            result[item["relativePath"]] = (item["metadata"]["size"], item["metadata"]["lastModDate"])
    require(result, "没有读到任何记录文件，停止安装。")
    return result


def verify_copy(folder, expected):
    sizes = {p.relative_to(folder).as_posix(): p.stat().st_size
             for p in folder.rglob("*") if p.is_file()}
    require(sizes == {k: v[0] for k, v in expected.items()}, "备份文件不完整。")
    hashes = {}
    for name in sizes:
        data = (folder / name).read_bytes()
        if name.endswith(".json"):
            doc = json.loads(data)
            ledger = doc.get("ledger", doc)
            require(ledger.get("schemaVersion") == 1 and isinstance(ledger.get("entries"), list)
                    and isinstance(ledger.get("categories"), list), "记录文件格式异常。")
        hashes[name] = hashlib.sha256(data).hexdigest()
    require(any(name.endswith(".json") for name in hashes), "未找到记录文件。")
    return hashes


def snapshot(config, target):
    before = manifest(config)
    device(config, "copy", "from", *DOMAIN, "--source", DATA, "--destination", target)
    hashes = verify_copy(target, before)
    require(before == manifest(config), "备份期间数据发生变化，请稍后重试。")
    return before, hashes


def export_source(revision, source):
    source.mkdir(parents=True)
    archive = run("git", "archive", revision, "TimeWeave", "TimeWeave.xcodeproj")
    run("/usr/bin/tar", "-xf", "-", "-C", source, input=archive)


def prepare_upgrade(config, revision, number, work):
    old = config["revision"]
    require(re.fullmatch("[0-9a-f]{40}", revision or "") and re.fullmatch("[0-9a-f]{40}", old)
            and old != revision, "请指定新版本的完整 Git 提交号。")
    require(re.fullmatch("[1-9][0-9]*", number or "") and re.fullmatch("[0-9]+", config["build"])
            and int(number) > int(config["build"]), "构建号须为大于当前构建的正整数。")
    require((ROOT / "source").is_dir() and not (ROOT / "source").is_symlink(), "原续签源码目录异常。")
    try:
        commit = run("git", "rev-parse", "--verify", revision + "^{commit}").decode().strip()
        require(commit == revision, "请直接指定提交，不接受标签对象。")
        run("git", "merge-base", "--is-ancestor", old, revision)
        run("git", "merge-base", "--is-ancestor", revision, "refs/remotes/origin/main")
    except subprocess.CalledProcessError as error:
        raise Stop("无法验证从旧版本到新版本再到 origin/main 的提交关系，请先更新远端引用。") from error
    export_source(revision, work / "source")
    return dict(config, revision=revision, build=number)


def activate_upgrade(previous, candidate, work):
    # The installation lock and pending.json cover both renames and the config swap.
    source = ROOT / "source"
    history = ROOT / "versions" / (previous["build"] + "-" + previous["revision"])
    history.mkdir(parents=True)
    shutil.copy2(ROOT / "config.json", history / "config.json")
    source.rename(history / "source")
    try:
        (work / "source").rename(source)
        save("config.json", candidate)
    except Exception:
        if source.exists():
            source.rename(work / "source")
        (history / "source").rename(source)
        raise


def renew(config, work, check=False, upgrade=None):
    target = config if upgrade is None else upgrade
    check_device(config, allow_usb=upgrade is not None)
    app, expires = build(target, work, work / "source" if upgrade is not None else None)
    require(expires > max(config["expires"], dt.datetime.now().timestamp() + 5 * 86400),
            "Xcode 未签发足够长的新描述文件，未覆盖安装。")
    before, hashes = snapshot(config, work / "data")
    backups = ROOT / "backups"
    backups.mkdir(exist_ok=True)
    dest = backups / dt.datetime.now(ZONE).strftime("%Y%m%d-%H%M%S-%f")
    (work / "data").rename(dest)
    if check:
        return "演练通过，%d 个文件已备份，新签名有效至 %s，未安装。" % (
            len(hashes), dt.datetime.fromtimestamp(expires, ZONE).isoformat())
    check_device(config, allow_usb=upgrade is not None)
    require(before == manifest(config), "安装前数据发生变化，未覆盖安装。")
    pending = {"backup": dest.name, "expires": expires}
    if upgrade is not None:
        pending.update(revision=target["revision"], build=target["build"])
    save("pending.json", pending)
    result = device(config, "install", "app", app)["installedApplications"]
    require(len(result) == 1 and result[0]["bundleID"] == BUNDLE and
            result[0]["installationURL"] == installed(target), "安装回执不匹配。")
    _, after = snapshot(target, work / "after")
    require(after == hashes, "安装前后记录不同，已保留备份，请人工核对。")
    target.update(url=result[0]["installationURL"], expires=expires)
    if upgrade is not None:
        return "已升级至构建 %s，安装前后 %d 个文件逐一校验一致。" % (target["build"], len(hashes))
    return "续签成功，安装前后 %d 个文件逐一校验一致。" % len(hashes)


def saturday(now):
    day = now.date() - dt.timedelta(days=(now.weekday() - 5) % 7)
    scheduled = dt.datetime.combine(day, dt.time(14), ZONE)
    return scheduled if scheduled <= now else scheduled - dt.timedelta(days=7)


def setup(args):
    require(not PLIST.exists() and not ROOT.exists(), "任务已存在，请勿重复初始化。")
    config = inspect_app(args.app, args.device)
    receipt = json.loads(args.receipt.read_text())["result"]["installedApplications"][0]
    require(receipt["bundleID"] == BUNDLE, "安装回执的应用标识不匹配。")
    config["url"] = receipt["installationURL"]
    check_device(config)
    config["revision"] = run("git", "rev-parse", "--verify", args.revision + "^{commit}").decode().strip()
    export_source(config["revision"], ROOT / "source")
    shutil.copyfile(__file__, ROOT / "renewal.py")
    config["completed"] = saturday(dt.datetime.now(ZONE)).isoformat()
    save("config.json", config)
    PLIST.parent.mkdir(exist_ok=True)
    write(PLIST, plistlib.dumps({
        "Label": LABEL, "ProgramArguments": ["/usr/bin/python3", "-I", str(ROOT / "renewal.py"), "scheduled"],
        "StartCalendarInterval": [dict(Weekday=d, Hour=h, Minute=0) for d, h in SLOTS],
        "RunAtLoad": True, "StandardErrorPath": str(ROOT / "errors.log"),
        "StandardOutPath": str(ROOT / "run.log"),
    }))


def execute(mode, revision=None, number=None):
    config = json.loads((ROOT / "config.json").read_text())
    now = dt.datetime.now(ZONE)
    slot = saturday(now).isoformat()
    if mode == "scheduled" and config["completed"] >= slot:
        return 0
    if mode == "scheduled" and (ROOT / "pending.json").exists():
        return 1
    try:
        require(not (ROOT / "pending.json").exists(), "上次安装结果待核对，已暂停自动安装。")
        with tempfile.TemporaryDirectory(dir=ROOT) as folder:
            work = Path(folder)
            if mode == "upgrade":
                candidate = prepare_upgrade(config, revision, number, work)
                message = renew(config, work, upgrade=candidate)
                candidate["completed"] = slot
                activate_upgrade(config, candidate, work)
                config = candidate
            else:
                message = renew(config, work, mode == "check")
        if mode != "check":
            if mode != "upgrade":
                config["completed"] = slot
                save("config.json", config)
            (ROOT / "pending.json").unlink()
            for old in sorted((ROOT / "backups").glob("????????-??????-??????"))[:-4]:
                shutil.rmtree(old, ignore_errors=True)
        ok = True
    except Exception as error:
        ok = False
        print(now.isoformat(), type(error).__name__, file=sys.stderr, flush=True)
        message = str(error) if isinstance(error, Stop) else "执行失败（%s），请检查构建日志。" % type(error).__name__
        if (ROOT / "pending.json").exists():
            message += " 安装结果待核对，已保留备份并暂停。"
    result = dict(time=now.isoformat(), mode=mode, ok=ok, message=message,
                  expires=dt.datetime.fromtimestamp(config["expires"], ZONE).isoformat())
    save("check.json" if mode == "check" else "status.json", result)
    print(json.dumps(result, ensure_ascii=False), flush=True)
    if mode == "scheduled":
        notice = message + (" 有效至 " + result["expires"][:16].replace("T", " ") if ok else "")
        try:
            run("/usr/bin/osascript", "-e", "on run argv", "-e",
                'display notification (item 1 of argv) with title "时序 · 无线续签"',
                "-e", "end run", notice, timeout=15)
        except (OSError, subprocess.SubprocessError):
            print("本机通知发送失败，请检查通知权限。", file=sys.stderr)
    return int(not ok)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(required=True, dest="mode")
    init = commands.add_parser("setup")
    init.add_argument("--app", type=Path, required=True)
    init.add_argument("--receipt", type=Path, required=True)
    init.add_argument("--device", required=True)
    init.add_argument("--revision", required=True)
    upgrade = commands.add_parser("upgrade")
    upgrade.add_argument("--revision", required=True)
    upgrade.add_argument("--build", required=True)
    commands.add_parser("check")
    commands.add_parser("scheduled")
    if (args := parser.parse_args()).mode == "setup":
        setup(args)
    else:
        with (ROOT / "lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if args.mode == "upgrade":
                raise SystemExit(execute(args.mode, args.revision, args.build))
            raise SystemExit(execute(args.mode))
