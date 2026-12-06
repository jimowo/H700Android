"""Seed the Magisk late_start installer on a fresh ext4 userdata image."""
import gzip
from pathlib import Path
import shutil
import subprocess
import tempfile

from package_002 import debugfs, install, run, sha
from package_h700_v6a import sparse_write
from verify_002 import RANGES, require


def seed_userdata(source, work, apk, expected_apk, patch5=False):
    disk = work / "userdata.ext4"
    offset, length = RANGES["userdata"]
    with gzip.open(source, "rb") as reader, disk.open("xb") as writer:
        reader.seek(offset)
        left = length
        while left:
            block = reader.read(min(left, 4 << 20))
            require(block, "Truncated userdata")
            sparse_write(writer, block)
            left -= len(block)
        writer.truncate(length)
    run(["/usr/sbin/e2fsck", "-fn", disk])
    require("File not found" in run_debugfs_stat(disk, "/adb"), "Expected factory userdata without /adb")
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="roc-seed-") as folder:
        temp = Path(folder)
        for dest in ("/adb", "/adb/service.d", "/adb/roc-firstboot"):
            debugfs(disk, "mkdir " + dest, writable=True)
            debugfs(disk, "set_inode_field " + dest + " mode 040700", writable=True)
        files = [
            (apk, "/adb/roc-firstboot/Magisk-v31.1.apk", "0600"),
            (Path(__file__).with_name("roc_install_manager.sh"), "/adb/service.d/40-roc-install-manager.sh", "0700"),
        ]
        if patch5:
            files.append((Path(__file__).with_name("roc_patch5_setup.sh"), "/adb/service.d/50-roc-patch5-setup.sh", "0700"))
        for src, dest, mode in files:
            local = temp / "input"
            shutil.copyfile(src, local)
            digest = sha(local)
            if src == apk:
                require(digest == expected_apk, "Manager APK mismatch")
            install(disk, local, dest, dict(kind="regular", mode=mode, uid=0, gid=0, selinux="u:object_r:adb_data_file:s0"), temp)
            out = temp / "readback"
            debugfs(disk, f"dump {dest} {out}")
            require(sha(out) == digest, "Installed content mismatch")
            out.unlink()
    run(["/usr/sbin/e2fsck", "-fn", disk])
    return disk


def run_debugfs_stat(disk, path):
    result = subprocess.run(["/usr/sbin/debugfs", "-R", "stat " + path, disk], capture_output=True, text=True, check=True)
    return result.stdout + result.stderr
