#!/usr/bin/env python3
"""Install the one Layrune entry, preserving the legacy app identity and all data.

Only app bundles are replaced. Keychain, preferences, Application Support and
running applications are never modified. Tests inject system tools and use a
temporary Applications directory.
"""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
import time
import uuid
import zipfile

BUNDLE_ID = "com.lgj.figmaworkbench"
EXECUTABLE = "FigmaWorkbench"
APP_NAME = "Layrune.app"
LEGACY_NAME = "Figman.app"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"


class InstallError(RuntimeError):
    pass


class SystemTools:
    @staticmethod
    def _run(arguments: list[str]) -> str:
        result = subprocess.run(arguments, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                text=True, check=False)
        if result.returncode != 0:
            raise InstallError(f"{Path(arguments[0]).name} failed (exit {result.returncode}).")
        return result.stdout.strip()

    def running_paths(self, paths: list[Path]) -> list[Path]:
        found = []
        for path in paths:
            expression = "^" + re.escape(str(path / "Contents/MacOS" / EXECUTABLE)) + "($| )"
            result = subprocess.run(["/usr/bin/pgrep", "-f", expression], stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL, check=False)
            if result.returncode == 0:
                found.append(path)
            elif result.returncode != 1:
                raise InstallError("Unable to confirm whether the app is running.")
        return found

    def extract(self, archive: Path, destination: Path) -> None:
        self._run(["/usr/bin/ditto", "-x", "-k", str(archive), str(destination)])

    def archive(self, bundle: Path, destination: Path) -> None:
        self._run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(bundle), str(destination)])

    def verify_signature(self, bundle: Path) -> None:
        self._run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(bundle)])

    def architecture(self, bundle: Path) -> str:
        return self._run(["/usr/bin/lipo", "-archs", str(bundle / "Contents/MacOS" / EXECUTABLE)])

    def unregister(self, bundle: Path) -> None:
        self._run([LSREGISTER, "-u", str(bundle)])

    def register(self, bundle: Path) -> None:
        self._run([LSREGISTER, "-f", str(bundle)])


def _move(source: Path, destination: Path) -> None:
    # Staging lives beside the installed app, so rename stays on one filesystem.
    os.replace(source, destination)


def _sync_file(path: Path) -> None:
    with path.open("rb") as handle:
        os.fsync(handle.fileno())


def _sync_directory(path: Path) -> None:
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def _metadata(bundle: Path) -> dict:
    if bundle.is_symlink() or not bundle.is_dir():
        raise InstallError(f"Refusing an unexpected app entry: {bundle}")
    contents = bundle / "Contents"
    info = contents / "Info.plist"
    if contents.is_symlink() or not contents.is_dir() or info.is_symlink():
        raise InstallError(f"Refusing a linked Info.plist: {bundle}")
    try:
        with info.open("rb") as handle:
            value = plistlib.load(handle)
    except (OSError, ValueError, plistlib.InvalidFileException):
        raise InstallError(f"Unable to validate app identity: {bundle}") from None
    if not isinstance(value, dict) or value.get("CFBundleIdentifier") != BUNDLE_ID or value.get("CFBundleExecutable") != EXECUTABLE:
        raise InstallError(f"Refusing to replace an unrelated app: {bundle}")
    return value


def _verify_new(bundle: Path, tools: SystemTools) -> None:
    metadata = _metadata(bundle)
    if metadata.get("CFBundleName") != "Layrune" or metadata.get("CFBundleDisplayName") != "Layrune":
        raise InstallError("The archive does not contain the expected Layrune release.")
    schemes = {scheme for entry in metadata.get("CFBundleURLTypes", [])
               for scheme in entry.get("CFBundleURLSchemes", [])}
    if schemes != {"figman"}:
        raise InstallError("The release must preserve the existing OAuth callback scheme.")
    binary = bundle / "Contents/MacOS" / EXECUTABLE
    if binary.is_symlink() or not binary.is_file():
        raise InstallError("The release executable is missing or linked.")
    tools.verify_signature(bundle)
    if tools.architecture(bundle).split() != ["arm64"]:
        raise InstallError("Only the Apple Silicon arm64 release can be installed.")


def _validate_archive(path: Path) -> None:
    if not path.is_file() or path.is_symlink():
        raise InstallError("The release archive is missing or linked.")
    try:
        with zipfile.ZipFile(path) as archive:
            entries = archive.infolist()
            if not entries or len(entries) > 10_000 or sum(x.file_size for x in entries) > 1_073_741_824:
                raise InstallError("The release archive exceeds the expected package size.")
            seen = set()
            for item in entries:
                part = PurePosixPath(item.filename)
                if (part.is_absolute() or not part.parts or ".." in part.parts or "\\" in item.filename
                        or part.parts[0] not in (APP_NAME, "__MACOSX")
                        or stat.S_ISLNK(item.external_attr >> 16) or item.flag_bits & 1
                        or item.filename in seen):
                    raise InstallError("The archive contains an unsafe or unexpected entry.")
                seen.add(item.filename)
            if f"{APP_NAME}/Contents/Info.plist" not in seen:
                raise InstallError("The release archive does not contain Layrune.app.")
    except (OSError, zipfile.BadZipFile):
        raise InstallError("The release archive is unreadable or invalid.") from None


def _archive_previous(bundle: Path, directory: Path, tools: SystemTools) -> Path:
    stem = f"{bundle.stem}-{time.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:12]}"
    temporary = directory / ("." + stem + ".partial.zip")
    destination = directory / (stem + ".zip")
    try:
        tools.archive(bundle, temporary)
        with zipfile.ZipFile(temporary) as archive:
            if archive.testzip() is not None or f"{bundle.name}/Contents/Info.plist" not in archive.namelist():
                raise InstallError("A previous-app backup failed verification.")
        os.chmod(temporary, 0o600)
        _sync_file(temporary)
        os.replace(temporary, destination)
        _sync_directory(directory)
        return destination
    except (OSError, zipfile.BadZipFile):
        raise InstallError("Unable to create a verified previous-app backup.") from None
    finally:
        if temporary.exists():
            temporary.unlink()


@contextlib.contextmanager
def _installation_lock(applications: Path):
    # Never unlink a flock file: unlinking lets a second process lock a new inode.
    flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
    descriptor = os.open(applications / ".layrune-install.lock", flags, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise InstallError("The installation lock is not a regular file.")
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise InstallError("Another Layrune installation is in progress.") from None
        yield
    finally:
        os.close(descriptor)


def install(archive: Path, applications: Path, backup_directory: Path, tools: SystemTools | None = None) -> dict:
    tools = tools or SystemTools()
    archive, applications, backup_directory = archive.absolute(), applications.absolute(), backup_directory.absolute()
    if applications.is_symlink() or not applications.is_dir():
        raise InstallError("The Applications destination must be an existing real directory.")
    if backup_directory.is_symlink():
        raise InstallError("The backup destination cannot be a symbolic link.")
    if not backup_directory.name.endswith(".noindex"):
        raise InstallError("Previous-app backups must be held in a .noindex directory.")
    backup_directory.mkdir(parents=True, exist_ok=True)
    with _installation_lock(applications):
        return _install_locked(archive, applications, backup_directory, tools)


def _install_locked(archive: Path, applications: Path, backups: Path, tools: SystemTools) -> dict:
    targets = [applications / LEGACY_NAME, applications / APP_NAME]
    canonical = targets[1]
    originals = [path for path in targets if path.exists() or path.is_symlink()]
    for path in originals:
        _metadata(path)
    if tools.running_paths(targets):
        raise InstallError("Figman or Layrune is running. Quit it normally before installing; imports and exports are not interrupted.")
    _validate_archive(archive)
    staging = Path(tempfile.mkdtemp(prefix=".layrune-install-", suffix=".noindex", dir=applications))
    os.chmod(staging, 0o700)
    extracted = staging / "incoming"
    previous = staging / "previous"
    extracted.mkdir(); previous.mkdir()
    staged = extracted / APP_NAME
    retained_archives: list[Path] = []
    moved: list[tuple[Path, Path]] = []
    installed = False
    touched_registration = False
    keep_staging = False
    committed_report = None
    try:
        tools.extract(archive, extracted)
        _verify_new(staged, tools)
        for path in originals:
            retained_archives.append(_archive_previous(path, backups, tools))
        # Close the slow extraction/backup interval before touching live bundles.
        if tools.running_paths(targets):
            raise InstallError("The app started during preparation. Quit it normally and retry.")
        if [path for path in targets if path.exists() or path.is_symlink()] != originals:
            raise InstallError("Installed app entries changed during preparation; retry safely.")
        for path in originals:
            _metadata(path)
        try:
            for path in originals:
                touched_registration = True
                tools.unregister(path)
                saved = previous / path.name
                _move(path, saved)
                moved.append((path, saved))
            _move(staged, canonical)
            installed = True
            tools.register(canonical)
            _verify_new(canonical, tools)
            if targets[0].exists() or targets[0].is_symlink():
                raise InstallError("The old app entry unexpectedly reappeared during installation.")
            _sync_directory(applications)
        except BaseException as failure:
            recovery_errors = []
            if installed:
                try:
                    tools.unregister(canonical)
                except BaseException:
                    recovery_errors.append("new app registration could not be removed")
                try:
                    _move(canonical, staged)
                except BaseException:
                    recovery_errors.append("new app could not be moved back to staging")
            for original, saved in reversed(moved):
                try:
                    if original.exists() or original.is_symlink():
                        raise InstallError("Original path is occupied; preserving both copies.")
                    _move(saved, original)
                except BaseException:
                    recovery_errors.append(f"restore failed for {original.name}")
            if touched_registration:
                for original in originals:
                    try:
                        _metadata(original)
                        tools.register(original)
                    except BaseException:
                        recovery_errors.append(f"registration restore failed for {original.name}")
            if recovery_errors:
                keep_staging = True
                raise InstallError("Installation failed and needs recovery: " + "; ".join(recovery_errors)
                                   + f". Recovery directory retained: {staging}. Verified backups retained: {backups}") from failure
            raise InstallError("Installation failed; original apps and registrations were restored. "
                               + (f"Verified backups retained: {backups}" if retained_archives else "No previous app was replaced.")) from failure
        committed_report = {"installed": str(canonical), "bundle_identifier": BUNDLE_ID,
                "architecture": "arm64", "legacy_entry_removed": not targets[0].exists(),
                "previous_app_archives": [str(path) for path in retained_archives],
                "user_data_modified": False, "credential_values_accessed": False}
        return committed_report
    finally:
        if not keep_staging:
            try:
                shutil.rmtree(staging)
            except OSError:
                # The transaction has either committed or fully restored its originals.
                # Nonessential cleanup cannot hide that result or delete verified ZIPs.
                if committed_report is not None:
                    committed_report["cleanup_warning"] = f"Installation completed; temporary .noindex directory retained: {staging}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--applications-dir", type=Path, default=Path("/Applications"))
    parser.add_argument("--backup-dir", type=Path, required=True)
    args = parser.parse_args()
    try:
        result = install(args.archive, args.applications_dir, args.backup_dir)
    except (InstallError, OSError, zipfile.BadZipFile) as error:
        print(f"Layrune installation stopped: {error}", file=__import__("sys").stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
