import datetime as dt
import json
from pathlib import Path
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
        self.stub("run")  # no system notifications
        self.stub("check_device")
        self.build = self.stub("build", return_value=("app", 4000000000))
        self.stub("installed", return_value="new")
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


if __name__ == "__main__":
    unittest.main()
