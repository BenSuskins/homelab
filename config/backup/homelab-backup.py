#!/usr/bin/env python3
"""Back up this host's app data to an encrypted restic repository on the NAS.

homelab-backup run            take a backup
homelab-backup restic ARGS    run restic against this host's repository
"""

import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

CONFIG_PATH = Path(os.environ.get("HOMELAB_BACKUP_CONFIG", "/etc/homelab-backup/config.json"))
SQLITE_SUFFIXES = {".db", ".sqlite", ".sqlite3"}
SQLITE_HEADER = b"SQLite format 3\x00"
RESTIC_REPOSITORY_MISSING = 10
RESTIC_FILES_UNREADABLE = 3
SUNDAY = 6


class Backup:
    def __init__(self, config):
        self.name = config["name"]
        self.source = Path(config["source"])
        self.staging = Path(config["staging"])
        self.mount = Path(config["mount"])
        self.metric = Path(config["metric"])
        self.excludes = config["excludes"]
        self.postgres = config["postgres"]
        self.keep = config["keep"]
        self.live_databases = []
        self.repository = self.mount / self.name
        self.environment = {
            **os.environ,
            "RESTIC_REPOSITORY": str(self.repository),
            "RESTIC_PASSWORD_FILE": config["password_file"],
            "RESTIC_CACHE_DIR": "/var/cache/homelab-backup",
            # restic's documented workaround for SMB (restic issue 2659).
            "GODEBUG": "asyncpreemptoff=1",
        }

    def restic(self, *arguments, check=True, quiet=False):
        output = subprocess.DEVNULL if quiet else None
        return subprocess.run(["restic", *arguments], env=self.environment, check=check, stdout=output)

    def run(self):
        failures = self.stage_databases()
        self.open_repository()
        self.save()
        self.restic(
            "forget", "--host", self.name, "--group-by", "host", "--prune",
            "--keep-daily", str(self.keep["daily"]),
            "--keep-weekly", str(self.keep["weekly"]),
            "--keep-monthly", str(self.keep["monthly"]),
        )
        if time.localtime().tm_wday == SUNDAY:
            self.test_restore()
        if failures:
            # The rest is saved, but the missing metric must still raise the alert.
            raise RuntimeError("could not copy: " + ", ".join(failures))
        self.record_success()

    def stage_databases(self):
        """Copy live databases, whose files can't be read safely while in use."""
        shutil.rmtree(self.staging, ignore_errors=True)
        self.staging.mkdir(parents=True, mode=0o700)
        failures = []
        for database in self.find_sqlite():
            self.live_databases.append(database)
            try:
                self.copy_sqlite(database)
            except (OSError, sqlite3.Error) as error:
                print(f"{database}: {error}", file=sys.stderr)
                failures.append(str(database))
        for entry in self.postgres:
            try:
                self.dump_postgres(entry)
            except (OSError, subprocess.CalledProcessError) as error:
                print(f"{entry['container']}: {error}", file=sys.stderr)
                failures.append(entry["container"])
        return failures

    def find_sqlite(self):
        excluded = {self.source / path for path in self.excludes}
        for directory, subdirectories, files in os.walk(self.source):
            parent = Path(directory)
            subdirectories[:] = [name for name in subdirectories if parent / name not in excluded]
            for name in files:
                path = parent / name
                if path.suffix not in SQLITE_SUFFIXES or path.is_symlink() or path in excluded:
                    continue
                if self.is_sqlite(path):
                    yield path

    @staticmethod
    def is_sqlite(path):
        try:
            with path.open("rb") as file:
                return file.read(len(SQLITE_HEADER)) == SQLITE_HEADER
        except FileNotFoundError:
            return False

    def copy_sqlite(self, database):
        copy = self.staging / "sqlite" / database.relative_to(self.source)
        self.create_parents(copy)
        original = sqlite3.connect(database, timeout=60)
        try:
            target = sqlite3.connect(copy)
            try:
                original.backup(target)
            finally:
                target.close()
        finally:
            original.close()
        self.copy_ownership(database, copy)

    def create_parents(self, copy):
        """Mirror directory ownership, so a restore can copy the tree straight back."""
        root = self.staging / "sqlite"
        root.mkdir(exist_ok=True)
        self.copy_ownership(self.source, root)
        directory = root
        for part in copy.relative_to(root).parent.parts:
            directory /= part
            directory.mkdir(exist_ok=True)
            self.copy_ownership(self.source / directory.relative_to(root), directory)

    @staticmethod
    def copy_ownership(source, target):
        details = source.stat()
        os.chown(target, details.st_uid, details.st_gid)
        shutil.copymode(source, target)

    def dump_postgres(self, entry):
        directory = self.staging / "postgres"
        directory.mkdir(exist_ok=True)
        with (directory / f"{entry['container']}.dump").open("wb") as file:
            subprocess.run(
                ["docker", "exec", entry["container"],
                 "pg_dump", "-U", entry["user"], "-Fc", entry["database"]],
                stdout=file, check=True,
            )

    def open_repository(self):
        # Only a missing repository may be created. A wrong password must fail.
        found = self.restic("cat", "config", check=False, quiet=True).returncode
        if found == RESTIC_REPOSITORY_MISSING:
            self.restic("init")
        elif found != 0:
            raise RuntimeError(f"could not open the repository (restic exit code {found})")
        self.restic("unlock")

    def save(self):
        excludes = [str(self.source / path) for path in self.excludes]
        for database in self.live_databases:
            excludes += [f"{database}{suffix}" for suffix in ("", "-wal", "-shm", "-journal")]
        with tempfile.NamedTemporaryFile("w", suffix=".txt") as file:
            file.writelines(f"{escape_pattern(path)}\n" for path in excludes)
            file.flush()
            command = ["backup", "--host", self.name, "--exclude-file", file.name,
                       str(self.source), str(self.staging)]
            # Apps delete files while restic reads them, so give it a second try.
            result = self.restic(*command, check=False)
            if result.returncode == RESTIC_FILES_UNREADABLE:
                result = self.restic(*command, check=False)
            result.check_returncode()

    def test_restore(self):
        self.restic("check", "--read-data-subset=5%")
        with tempfile.TemporaryDirectory(dir=self.staging.parent) as target:
            self.restic("restore", "latest", "--host", self.name, "--verify",
                        "--include", str(self.staging), "--target", target)

    def record_success(self):
        temporary = self.metric.with_suffix(".tmp")
        temporary.write_text(f"backup_last_success_timestamp_seconds {int(time.time())}\n")
        temporary.chmod(0o644)
        temporary.replace(self.metric)


def escape_pattern(path):
    for character in "\\*?[$":
        path = path.replace(character, "$$" if character == "$" else f"\\{character}")
    return path


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ("run", "restic"):
        sys.exit(__doc__)
    backup = Backup(json.loads(CONFIG_PATH.read_text()))
    mounted_here = not backup.mount.is_mount()
    if mounted_here:
        # Without the NAS this fails, rather than filling the VM's own disk.
        subprocess.run(["mount", str(backup.mount)], check=True)
    try:
        if sys.argv[1] == "restic":
            sys.exit(backup.restic(*sys.argv[2:], check=False).returncode)
        backup.run()
    finally:
        if mounted_here:
            subprocess.run(["umount", str(backup.mount)], check=False)


if __name__ == "__main__":
    main()
