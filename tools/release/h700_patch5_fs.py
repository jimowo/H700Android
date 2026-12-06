"""Transplant selected patch5 files into copies of the official user filesystems."""
import hashlib
import re
import shutil
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path, PurePosixPath

from package_002 import debugfs, install, metadata, run, sha
from verify_002 import require

NAV = "/system/app/ROCNavigation/ROCNavigation.apk"
STOCK_NAV = "8b3227dc5db5d3fa79a6d99d26647f4c2746f4ecd864609f0d23a29ff61c55d8"


def listing(image, path):
    result = debugfs(image, "ls -p " + path)
    return {parts[5]: int(parts[2], 8) for line in result.splitlines()
            if line.startswith("/") and len(parts := line.split("/")) >= 7 and parts[1] != "0"
            and parts[5] not in (".", "..", "")}


def present(image, path):
    p = PurePosixPath(path)
    return p.name in listing(image, str(p.parent))


def readfile(image, path, dest):
    if dest.exists():
        dest.unlink()
    debugfs(image, f"dump {path} {dest}")
    require(dest.is_file(), "Missing file in image: " + path)
    return dest


class Filesystem:
    def __init__(self, official, donor, work, name):
        self.donor = donor
        self.image = work / (name + ".ext4")
        self.work = work
        self.changed = {}
        run(["cp", "--sparse=always", "--reflink=auto", official, self.image])
        run(["/usr/sbin/e2fsck", "-fn", self.image])

    def directory(self, path):
        if path == "/" or present(self.image, path):
            return
        self.directory(str(PurePosixPath(path).parent))
        meta = metadata(self.donor, path)
        require(meta["kind"] == "directory", "Invalid donor directory " + path)
        debugfs(self.image, "mkdir " + path, True)
        for key, value in (("mode", "040" + meta["mode"]), ("uid", meta["uid"]), ("gid", meta["gid"])):
            debugfs(self.image, f"set_inode_field {path} {key} {value}", True)
        label = self.work / "dir-label"
        label.write_bytes(meta["selinux"].encode() + b"\0")
        debugfs(self.image, f"ea_set -f {label} {path} security.selinux", True)
        require(metadata(self.image, path) == meta, "Directory metadata mismatch " + path)

    def file(self, path, local=None, meta=None):
        self.directory(str(PurePosixPath(path).parent))
        exists = present(self.image, path)
        attrs = meta or metadata(self.image if exists else self.donor, path)
        require(attrs["kind"] == "regular", "Expected regular file: " + path)
        src = local or readfile(self.donor, path, self.work / "donor-file")
        digest = sha(src)
        install(self.image, src, path, attrs, self.work, replace=exists)
        require(sha(readfile(self.image, path, self.work / "readback")) == digest, "Mismatch: " + path)
        self.changed[path] = digest

    def remove(self, path):
        if not present(self.image, path):
            return
        meta = metadata(self.image, path)
        if meta["kind"] == "directory":
            for leaf in listing(self.image, path):
                self.remove(path + "/" + leaf)
            debugfs(self.image, "rmdir " + path, True)
        else:
            debugfs(self.image, "rm " + path, True)
        require(not present(self.image, path), "Removal failed " + path)

    def finish(self):
        run(["/usr/sbin/e2fsck", "-fn", self.image])


def merge_xml(fs, path, select, identity):
    """Replace selected XML records while retaining unrelated official records."""
    official = readfile(fs.image, path, fs.work / "base.xml")
    donor = readfile(fs.donor, path, fs.work / "donor.xml")
    root, other = ET.parse(official).getroot(), ET.parse(donor).getroot()
    incoming = [node for node in other if select(node)]
    require(incoming, "Missing requested records " + path)
    ids = {identity(node) for node in incoming}
    for node in list(root):
        if select(node) and identity(node) in ids:
            root.remove(node)
    root.extend(incoming)
    ET.ElementTree(root).write(official, encoding="utf-8", xml_declaration=True)
    fs.file(path, official)
