import datetime as dt
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import renewal as r


class RenewalTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        self.stub("ROOT", new=self.root)
        self.config = dict(device="phone", build="3", version="0.1.0", url="old",
                           completed="", expires=0)
        r.save("config.json", self.config)

    def stub(self, key, **kwargs):
        p = patch.object(r, key, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def test_saturday_boundary_and_delayed_wakeup(self):
        slot = dt.datetime(2026, 12, 26, 14, tzinfo=r.ZONE)
        self.assertEqual(r.saturday(slot - dt.timedelta(seconds=1)), slot - dt.timedelta(days=7))
        self.assertEqual(r.saturday(slot), slot)
        self.assertEqual(r.saturday(slot + dt.timedelta(days=2)), slot)
        self.assertEqual(r.SLOTS, [(6, 14), (6, 20), (0, 10)])

    def test_profile_restored_on_build_failure(self):
        folder = self.root / "cache"
        folder.mkdir()
        self.stub("PROFILES", new=folder)
        for key in ["target", "other"]:
            (folder / (key + ".mobileprovision")).write_text(key)
        self.stub("profile", side_effect=lambda path: dict(
            LocalProvision=True, ProvisionedDevices=["phone"],
            Entitlements={"application-identifier": "T." + (r.BUNDLE if path.stem == "target" else "other")}))
        with self.assertRaises(RuntimeError):
            with r.request_new_profile(dict(team="T", device="phone")):
                self.assertFalse((folder / "target.mobileprovision").exists())
                self.assertTrue((folder / "other.mobileprovision").exists())
                raise RuntimeError()
        self.assertEqual((folder / "target.mobileprovision").read_text(), "target")

    def test_incomplete_or_malformed_backup_rejected(self):
        expected = {"ledger.json": (2, 1)}
        with self.assertRaises(r.Stop):
            r.verify_copy(self.root, expected)
        target = self.root / "copy"
        target.mkdir()
        (target / "ledger.json").write_text("{}")
        with self.assertRaises(r.Stop):
            r.verify_copy(target, expected)

    def simulate(self):
        self.commands = self.stub("run")  # no external commands
        self.check = self.stub("check_device")
        self.build = self.stub("build", return_value=("app", 4000000000))
        self.installed = self.stub("installed", return_value="new")
        self.install = self.stub("device", return_value={"installedApplications": [
            {"installationURL": "new", "bundleID": r.BUNDLE}]})
        self.files = self.stub("manifest", return_value={"file": (30, 1)})

        def snapshot(config, dest):
            dest.mkdir()
            (dest / "file").write_text("backup")
            return {"file": (30, 1)}, {"file": "hash"}

        self.copy = self.stub("snapshot", side_effect=snapshot)

    def test_success_then_retry_skipped(self):
        self.simulate()
        self.assertEqual(r.execute("scheduled"), 0)
        self.assertEqual(r.execute("scheduled"), 0)
        self.assertEqual(self.install.call_count, 1)
        self.assertEqual(self.install.call_args.args[1:3], ("install", "app"))
        self.assertEqual(self.copy.call_count, 2)
        self.assertEqual(json.loads((self.root / "config.json").read_text())["url"], "new")

    def test_check_never_installs(self):
        self.simulate()
        self.assertEqual(r.execute("check"), 0)
        self.install.assert_not_called()
        self.assertEqual(self.config, json.loads((self.root / "config.json").read_text()))

    def test_no_install_if_profile_not_extended(self):
        self.simulate()
        r.save("config.json", dict(self.config, expires=4000000000))
        self.assertEqual(r.execute("scheduled"), 1)
        self.install.assert_not_called()

    def test_failure_before_install_can_retry(self):
        self.simulate()
        self.files.return_value = {"file": (30, 2)}
        self.assertEqual(r.execute("scheduled"), 1)
        self.install.assert_not_called()
        self.files.return_value = {"file": (30, 1)}
        self.assertEqual(r.execute("scheduled"), 0)

    def test_new_installation_blocked(self):
        self.stub("installed", return_value="unexpected")
        with self.assertRaises(r.Stop):
            r.check_device(self.config)

    def test_uncertain_install_stops_retries_and_preserves_backup(self):
        self.simulate()
        self.install.side_effect = r.Stop("offline")
        self.assertEqual(r.execute("scheduled"), 1)
        self.assertEqual(r.execute("scheduled"), 1)
        self.assertEqual(self.install.call_count, 1)
        self.assertTrue((self.root / "pending.json").exists())
        self.assertEqual(next((self.root / "backups").glob("*/file")).read_text(), "backup")

    def test_mismatched_records_block_further_installs(self):
        self.simulate()
        copy = self.copy.side_effect

        def changed(config, dest):
            manifest, hashes = copy(config, dest)
            if dest.name == "after":
                hashes["file"] = "changed"
            return manifest, hashes

        self.copy.side_effect = changed
        self.assertEqual(r.execute("scheduled"), 1)
        self.assertEqual(r.execute("scheduled"), 1)
        self.assertEqual(self.install.call_count, 1)

    def test_only_manual_upgrade_allows_usb(self):
        self.stub("installed", return_value="old")
        details = {"connectionProperties": {"transportType": "wired"},
                   "deviceProperties": {"developerModeStatus": "enabled"}}
        self.stub("device", return_value=details)
        with self.assertRaises(r.Stop):
            r.check_device(self.config)
        r.check_device(self.config, allow_usb=True)
        details["connectionProperties"]["transportType"] = "localNetwork"
        r.check_device(self.config)
        r.check_device(self.config, allow_usb=True)
        details["deviceProperties"]["developerModeStatus"] = "disabled"
        with self.assertRaises(r.Stop):
            r.check_device(self.config, allow_usb=True)

    def simulate_upgrade(self):
        self.simulate()
        self.old, self.new = "a" * 40, "b" * 40
        self.config.update(revision=self.old, build="6", team="T")
        r.save("config.json", self.config)
        (self.root / "source").mkdir()
        (self.root / "source/main.swift").write_text("old")
        self.history = self.root / "versions" / ("6-" + self.old)

        def fake_run(*cmd, **kwargs):
            if cmd == ("git", "rev-parse", "--verify", self.new + "^{commit}"):
                return self.new.encode()
            if cmd == ("git", "merge-base", "--is-ancestor", self.old, self.new):
                return b""
            if cmd == ("git", "merge-base", "--is-ancestor", self.new, "refs/remotes/origin/main"):
                return b""
            if cmd == ("git", "archive", self.new, "TimeWeave", "TimeWeave.xcodeproj"):
                return b"archive"
            if cmd[0] == "/usr/bin/tar" and kwargs.get("input") == b"archive":
                (cmd[-1] / "main.swift").write_text("new")
                return b""
            raise AssertionError(cmd)

        self.commands.side_effect = fake_run

    def assert_still_pinned(self):
        self.assertEqual(json.loads((self.root / "config.json").read_text()), self.config)
        self.assertEqual((self.root / "source/main.swift").read_text(), "old")

    def test_upgrade_verifies_candidate_then_pins_and_preserves_previous(self):
        self.simulate_upgrade()

        def build(config, work, source):
            self.assert_still_pinned()
            self.assertEqual((config["build"], config["team"]), ("7", "T"))
            self.assertEqual((source / "main.swift").read_text(), "new")
            return "app", 4000000000

        self.build.side_effect = build
        self.assertEqual(r.execute("upgrade", self.new, "7"), 0)
        self.assertEqual(self.check.call_count, 2)
        for args, kwargs in self.check.call_args_list:
            self.assertEqual(args[0], self.config)
            self.assertTrue(kwargs["allow_usb"])
        self.assertEqual([call.args[0]["build"] for call in self.copy.call_args_list], ["6", "7"])
        self.assertEqual(self.installed.call_args.args[0]["build"], "7")
        current = json.loads((self.root / "config.json").read_text())
        self.assertEqual(current, dict(self.config, revision=self.new, build="7", url="new",
                                       expires=4000000000, completed=r.saturday(dt.datetime.now(r.ZONE)).isoformat()))
        self.assertEqual((self.root / "source/main.swift").read_text(), "new")
        self.assertEqual((self.history / "source/main.swift").read_text(), "old")
        self.assertEqual(json.loads((self.history / "config.json").read_text()), self.config)
        self.assertFalse((self.root / "pending.json").exists())
        self.assertEqual(r.execute("scheduled"), 0)
        self.install.assert_called_once()

    def test_upgrade_rejects_invalid_build_revision_or_history_before_device_access(self):
        self.simulate_upgrade()
        for commit, number in [(self.old, "7"), ("HEAD", "7"), (self.new[:8], "7"),
                               (self.new, "6"), (self.new, "5"), (self.new, "07"), (self.new, "7.2")]:
            self.assertEqual(r.execute("upgrade", commit, number), 1)
        self.commands.assert_not_called()
        success = self.commands.side_effect
        for rejected in (self.old, self.new):
            def reject(*args, **kwargs):
                if args[:4] == ("git", "merge-base", "--is-ancestor", rejected):
                    raise subprocess.CalledProcessError(1, args)
                return success(*args, **kwargs)
            self.commands.side_effect = reject
            self.assertEqual(r.execute("upgrade", self.new, "7"), 1)
        self.check.assert_not_called()
        self.build.assert_not_called()
        self.install.assert_not_called()
        self.assert_still_pinned()

    def test_upgrade_does_not_install_if_backup_changed(self):
        self.simulate_upgrade()
        self.files.return_value = {"file": (30, 2)}
        self.assertEqual(r.execute("upgrade", self.new, "7"), 1)
        self.assert_still_pinned()
        self.install.assert_not_called()
        self.assertFalse((self.root / "pending.json").exists())

    def test_upgrade_bad_receipt_blocks_manual_and_scheduled_retries(self):
        self.simulate_upgrade()
        self.installed.return_value = "unexpected"
        self.assertEqual(r.execute("upgrade", self.new, "7"), 1)
        self.assert_still_pinned()
        pending = json.loads((self.root / "pending.json").read_text())
        self.assertEqual((pending["revision"], pending["build"]), (self.new, "7"))
        self.assertEqual((self.root / "backups" / pending["backup"] / "file").read_text(), "backup")
        self.assertEqual(r.execute("upgrade", self.new, "7"), 1)
        self.assertEqual(r.execute("scheduled"), 1)
        self.install.assert_called_once()

    def test_upgrade_restores_old_source_if_config_write_fails(self):
        self.simulate_upgrade()
        save = r.save

        def fail(name, value):
            if name == "config.json":
                raise OSError("disk full")
            save(name, value)

        self.stub("save", side_effect=fail)
        self.assertEqual(r.execute("upgrade", self.new, "7"), 1)
        self.assert_still_pinned()
        self.assertTrue((self.root / "pending.json").exists())
        self.install.assert_called_once()


if __name__ == "__main__":
    unittest.main()
