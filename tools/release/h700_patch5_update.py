"""Make a TF2 recovery update from the same verified sparse images as the user build."""
import hashlib
import os
from pathlib import Path
import tempfile
import zipfile

from verify_002 import RANGES, require, sha


def package_tf2(product, output, raw_hashes):
    output = Path(output)
    require(not output.exists(), "TF2 output already exists")
    inputs = {name: product / (name + ".img") for name in ("system", "vendor")}
    lines = ["format=1", "family=roc004-user-patch5", "name=ROC OS 0.0.4 user patch5", "build_id=roc-004-user-patch5"]
    for name, path in inputs.items():
        with path.open("rb") as reader:
            header = reader.read(28)
        require(len(header) == 28 and header[:4] == bytes.fromhex("3aff26ed"), "Invalid Android sparse image")
        block = int.from_bytes(header[12:16], "little")
        size = block * int.from_bytes(header[16:20], "little")
        require(size == RANGES[name][1], "Wrong expanded partition size: " + name)
        lines.extend((f"{name}_sparse_sha256={sha(path)}", f"{name}_raw_bytes={size}", f"{name}_raw_sha256={raw_hashes[name]}"))
    manifest = ("\n".join(lines) + "\n").encode("ascii")
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        candidate = Path(folder) / "roc-update.zip"
        with zipfile.ZipFile(candidate, "x", zipfile.ZIP_DEFLATED, compresslevel=1) as package:
            package.writestr("META/MANIFEST", manifest)
            for key, path in inputs.items():
                package.write(path, key + ".img")
        with zipfile.ZipFile(candidate) as package:
            require(package.read("META/MANIFEST") == manifest, "TF2 manifest mismatch")
            for key, path in inputs.items():
                with package.open(key + ".img") as reader:
                    digest = hashlib.file_digest(reader, "sha256").hexdigest()
                require(f"{key}_sparse_sha256={digest}" in lines, "TF2 member readback mismatch")
        os.link(candidate, output)
