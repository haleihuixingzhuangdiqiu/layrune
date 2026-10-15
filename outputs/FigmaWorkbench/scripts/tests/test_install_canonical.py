import importlib.util
from pathlib import Path
import plistlib
import shutil
import tempfile
import unittest
from unittest.mock import patch
import zipfile

SPEC = importlib.util.spec_from_file_location("install_canonical", Path(__file__).resolve().parents[1] / "install-canonical.py")
installer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(installer)


def make_bundle(parent, name, payload="old", identity=installer.BUNDLE_ID):
    bundle = parent / name
    (bundle / "Contents/MacOS").mkdir(parents=True)
    (bundle / "Contents/Resources").mkdir()
    data = {"CFBundleIdentifier": identity, "CFBundleExecutable": installer.EXECUTABLE,
            "CFBundleName": bundle.stem, "CFBundleDisplayName": bundle.stem,
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["figman"]}]}
    (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(data))
    (bundle / "Contents/MacOS" / installer.EXECUTABLE).write_text(payload)
    (bundle / "Contents/Resources/icon.icns").write_bytes(b"synthetic icon")
    return bundle


def package(bundle, archive):
    with zipfile.ZipFile(archive, "w") as output:
        for path in sorted(bundle.rglob("*")):
            if path.is_file():
                output.write(path, str(path.relative_to(bundle.parent)))


class FakeTools:
    def __init__(self, registered=()):
        self.registered = set(registered)
        self.running = []
        self.running_on_second_probe = False
        self.probes = 0
        self.arch = "arm64"
        self.signature_calls = 0
        self.fail_signature_call = None
        self.fail_registration_once = False
        self.fail_unregister_call = None
        self.unregister_calls = 0
        self.fail_archive_call = None
        self.archive_calls = 0
        self.events = []

    def running_paths(self, paths):
        self.probes += 1
        if self.running_on_second_probe and self.probes == 2:
            return paths[:1]
        return self.running

    def extract(self, archive, destination):
        with zipfile.ZipFile(archive) as source:
            source.extractall(destination)

    def archive(self, bundle, destination):
        self.archive_calls += 1
        if self.archive_calls == self.fail_archive_call:
            raise installer.InstallError("Injected backup failure")
        package(bundle, destination)

    def verify_signature(self, bundle):
        self.signature_calls += 1
        if self.signature_calls == self.fail_signature_call:
            raise installer.InstallError("Injected codesign failure")

    def architecture(self, bundle):
        return self.arch

    def unregister(self, bundle):
        self.events.append(("unregister", bundle))
        self.unregister_calls += 1
        if self.unregister_calls == self.fail_unregister_call:
            raise installer.InstallError("Injected unregister failure")
        self.registered.discard(bundle)

    def register(self, bundle):
        self.events.append(("register", bundle))
        if self.fail_registration_once:
            self.fail_registration_once = False
            raise installer.InstallError("Injected register failure")
        self.registered.add(bundle)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="layrune-installer-test-")
        self.root = Path(self.tmp.name)
        self.apps = self.root / "Applications"
        self.apps.mkdir()
        self.backups = self.root / "retired-apps.noindex"
        source = make_bundle(self.root / "release", "Layrune.app", "new-release")
        self.archive = self.root / "Layrune.zip"
        package(source, self.archive)
        self.tools = FakeTools()
        self.user_data = self.root / "Application Support" / "FigmaWorkbench" / "workspace.json"
        self.user_data.parent.mkdir(parents=True)
        self.user_data.write_text('{"real_project_placeholder":"must survive"}')

    def tearDown(self):
        self.tmp.cleanup()

    def existing(self, name, payload=None, identity=installer.BUNDLE_ID):
        result = make_bundle(self.apps, name, payload or name, identity)
        self.tools.registered.add(result)
        return result

    def run_install(self):
        return installer.install(self.archive, self.apps, self.backups, self.tools)

    def payload(self, name):
        return (self.apps / name / "Contents/MacOS" / installer.EXECUTABLE).read_text()

    def assert_originals_restored(self, names):
        for name in names:
            self.assertEqual(self.payload(name), name)
        self.assertEqual(self.tools.registered, {self.apps / name for name in names})
        self.assertEqual(sorted(p.name for p in self.apps.glob("*.app")), sorted(names))
        self.assertEqual(list(self.apps.glob(".layrune-install-*.noindex")), [])
        self.assertEqual(self.user_data.read_text(), '{"real_project_placeholder":"must survive"}')

    def test_first_install_leaves_only_canonical_app(self):
        report = self.run_install()
        self.assertEqual(self.payload("Layrune.app"), "new-release")
        self.assertEqual(report["previous_app_archives"], [])
        self.assertEqual(self.tools.registered, {self.apps / "Layrune.app"})
        self.assertEqual(list(self.apps.glob("*.app")), [self.apps / "Layrune.app"])

    def test_migrate_old_app_keeps_verified_zip_and_user_data(self):
        self.existing("Figman.app")
        result = self.run_install()
        self.assertFalse((self.apps / "Figman.app").exists())
        self.assertEqual(self.payload("Layrune.app"), "new-release")
        self.assertEqual(self.tools.registered, {self.apps / "Layrune.app"})
        self.assertEqual(len(result["previous_app_archives"]), 1)
        with zipfile.ZipFile(result["previous_app_archives"][0]) as backup:
            self.assertEqual(backup.read("Figman.app/Contents/MacOS/FigmaWorkbench"), b"Figman.app")
            self.assertFalse(any("workspace.json" in item for item in backup.namelist()))
        self.assertEqual(self.user_data.read_text(), '{"real_project_placeholder":"must survive"}')

    def test_reinstall_new_name(self):
        self.existing("Layrune.app")
        self.run_install()
        self.assertEqual(self.payload("Layrune.app"), "new-release")
        self.assertEqual(len(list(self.backups.glob("*.zip"))), 1)

    def test_both_old_paths_archived_and_only_one_new_entry(self):
        self.existing("Figman.app"); self.existing("Layrune.app")
        self.run_install()
        self.assertEqual(len(list(self.backups.glob("*.zip"))), 2)
        self.assertEqual(list(self.apps.glob("*.app")), [self.apps / "Layrune.app"])
        self.assertEqual(self.tools.registered, {self.apps / "Layrune.app"})

    def test_unrelated_bundle_is_never_touched(self):
        original = self.existing("Layrune.app", identity="com.example.unrelated")
        with self.assertRaisesRegex(installer.InstallError, "unrelated"):
            self.run_install()
        self.assertEqual(self.payload("Layrune.app"), "Layrune.app")
        self.assertEqual(self.tools.registered, {original})
        self.assertEqual(self.tools.events, [])
        self.assertEqual(list(self.backups.glob("*.zip")), [])

    def test_running_either_name_stops_before_unpacking(self):
        for name in ("Figman.app", "Layrune.app"):
            with self.subTest(name=name):
                self.tools.running = [self.apps / name]
                with self.assertRaisesRegex(installer.InstallError, "running"):
                    self.run_install()
                self.assertEqual(self.tools.signature_calls, 0)
                self.assertEqual(self.tools.events, [])

    def test_app_starting_during_backup_is_not_interrupted(self):
        self.existing("Figman.app")
        self.tools.running_on_second_probe = True
        with self.assertRaisesRegex(installer.InstallError, "started during"):
            self.run_install()
        self.assert_originals_restored(["Figman.app"])
        self.assertEqual(self.tools.events, [])
        self.assertEqual(len(list(self.backups.glob("*.zip"))), 1)

    def test_codesign_failure_preserves_original(self):
        self.existing("Figman.app")
        self.tools.fail_signature_call = 1
        with self.assertRaisesRegex(installer.InstallError, "codesign"):
            self.run_install()
        self.assert_originals_restored(["Figman.app"])
        self.assertEqual(self.tools.events, [])

    def test_non_arm64_preserves_original(self):
        self.existing("Figman.app")
        self.tools.arch = "x86_64 arm64"
        with self.assertRaisesRegex(installer.InstallError, "arm64"):
            self.run_install()
        self.assert_originals_restored(["Figman.app"])

    def test_unexpected_callback_scheme_rejected(self):
        source = self.root / "release/Layrune.app/Contents/Info.plist"
        info = plistlib.loads(source.read_bytes())
        info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] = ["layrune"]
        source.write_bytes(plistlib.dumps(info)); package(source.parents[1], self.archive)
        with self.assertRaisesRegex(installer.InstallError, "OAuth"):
            self.run_install()
        self.assertEqual(self.tools.events, [])

    def test_traversal_zip_rejected_before_extract(self):
        with zipfile.ZipFile(self.archive, "a") as package:
            package.writestr("Layrune.app/../../escaped.txt", "forbidden")
        with self.assertRaisesRegex(installer.InstallError, "unsafe"):
            self.run_install()
        self.assertFalse((self.root / "escaped.txt").exists())
        self.assertEqual(self.tools.signature_calls, 0)

    def test_new_move_failure_restores_both_paths_and_registrations(self):
        self.existing("Figman.app"); self.existing("Layrune.app")
        original_move = installer._move
        def move(source, destination):
            if source.parent.name == "incoming":
                raise OSError("Injected move failure")
            original_move(source, destination)
        with patch.object(installer, "_move", side_effect=move):
            with self.assertRaisesRegex(installer.InstallError, "were restored"):
                self.run_install()
        self.assert_originals_restored(["Figman.app", "Layrune.app"])
        self.assertEqual(len(list(self.backups.glob("*.zip"))), 2)

    def test_registration_failure_restores_originals(self):
        self.existing("Figman.app"); self.existing("Layrune.app")
        self.tools.fail_registration_once = True
        with self.assertRaisesRegex(installer.InstallError, "were restored"):
            self.run_install()
        self.assert_originals_restored(["Figman.app", "Layrune.app"])
        self.assertEqual(len(list(self.backups.glob("*.zip"))), 2)

    def test_unregistration_failure_restores_already_moved_app(self):
        self.existing("Figman.app"); self.existing("Layrune.app")
        self.tools.fail_unregister_call = 2
        with self.assertRaisesRegex(installer.InstallError, "were restored"):
            self.run_install()
        self.assert_originals_restored(["Figman.app", "Layrune.app"])

    def test_post_install_verification_failure_rolls_back(self):
        self.existing("Figman.app")
        self.tools.fail_signature_call = 2
        with self.assertRaisesRegex(installer.InstallError, "were restored"):
            self.run_install()
        self.assert_originals_restored(["Figman.app"])

    def test_second_backup_failure_does_not_delete_first_backup_or_apps(self):
        self.existing("Figman.app"); self.existing("Layrune.app")
        self.tools.fail_archive_call = 2
        with self.assertRaisesRegex(installer.InstallError, "backup"):
            self.run_install()
        self.assert_originals_restored(["Figman.app", "Layrune.app"])
        self.assertEqual(self.tools.events, [])
        self.assertEqual(len(list(self.backups.glob("*.zip"))), 1)

    def test_rollback_failure_preserves_recovery_directory_and_all_zips(self):
        self.existing("Figman.app"); self.existing("Layrune.app")
        self.tools.fail_registration_once = True
        original_move = installer._move
        def move(source, destination):
            if source.parent.name == "previous" and source.name == "Figman.app":
                raise OSError("Injected rollback failure")
            original_move(source, destination)
        with patch.object(installer, "_move", side_effect=move):
            with self.assertRaisesRegex(installer.InstallError, "Recovery directory retained"):
                self.run_install()
        recovery = list(self.apps.glob(".layrune-install-*.noindex"))
        self.assertEqual(len(recovery), 1)
        self.assertTrue((recovery[0] / "previous/Figman.app/Contents/Info.plist").is_file())
        self.assertEqual(self.payload("Layrune.app"), "Layrune.app")
        self.assertEqual(len(list(self.backups.glob("*.zip"))), 2)

    def test_first_install_registration_failure_leaves_no_app(self):
        self.tools.fail_registration_once = True
        with self.assertRaisesRegex(installer.InstallError, "were restored"):
            self.run_install()
        self.assertEqual(list(self.apps.glob("*.app")), [])
        self.assertEqual(self.tools.registered, set())
        self.assertEqual(list(self.apps.glob(".layrune-install-*.noindex")), [])

    def test_symlink_zip_entry_is_rejected(self):
        item = zipfile.ZipInfo("Layrune.app/Contents/Resources/linked")
        item.create_system = 3
        item.external_attr = 0o120777 << 16
        with zipfile.ZipFile(self.archive, "a") as package:
            package.writestr(item, "../../../../outside")
        with self.assertRaisesRegex(installer.InstallError, "unsafe"):
            self.run_install()
        self.assertEqual(self.tools.signature_calls, 0)
        self.assertEqual(self.tools.events, [])

    def test_concurrent_installer_cannot_acquire_same_destination(self):
        with installer._installation_lock(self.apps):
            with self.assertRaisesRegex(installer.InstallError, "in progress"):
                self.run_install()
        self.assertEqual(self.tools.probes, 0)

    def test_symlink_app_entry_is_rejected(self):
        target = make_bundle(self.root / "elsewhere", "Figman.app")
        (self.apps / "Figman.app").symlink_to(target, target_is_directory=True)
        with self.assertRaisesRegex(installer.InstallError, "unexpected"):
            self.run_install()
        self.assertTrue((self.apps / "Figman.app").is_symlink())
        self.assertTrue(target.exists())
        self.assertEqual(self.tools.events, [])


if __name__ == "__main__":
    unittest.main()
