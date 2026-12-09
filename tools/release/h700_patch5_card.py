"""Build a patch5 card by transplanting selected files into locked official user partitions."""
import gzip
import hashlib
import json
import os
import subprocess
import struct
import tempfile
from pathlib import Path

from h700_firstboot import seed_userdata
from h700_magisk_boot import APK_SHA256
from h700_patch5_boot import recovery_pair
from h700_patch5_fs import Filesystem, NAV, STOCK_NAV, listing, present, readfile
from h700_patch5_update import package_tf2
from verify_002 import RANGES, RAW_BYTES, require, sha, stream_ranges, verify_gpt

DONOR_SHA = "07dbf5cf55d80dfb7a77a244f97be19a7ae1e8e2f4f671066ff5c14214d2e1e8"
MIB = 1024**2


def extract(reader, path, size):
    with path.open("xb") as writer:
        remaining = size
        while remaining:
            chunk = reader.read(min(4*MIB, remaining))
            require(chunk, "Short donor partition")
            if chunk.count(0) == len(chunk):
                writer.seek(len(chunk), 1)
            else:
                writer.write(chunk)
            remaining -= len(chunk)
        writer.truncate(size)


def sparse(raw, output):
    chunk_size = MIB
    size = raw.stat().st_size
    require(size % chunk_size == 0, "Unexpected partition alignment")
    with raw.open("rb") as src, output.open("xb") as dst:
        dst.write(struct.pack("<IHHHHIIII", 0xed26ff3a, 1, 0, 28, 12, 4096, size//4096, size//chunk_size, 0))
        while block := src.read(chunk_size):
            zero = block.count(0) == len(block)
            data = bytes(4) if zero else block
            dst.write(struct.pack("<HHII", 0xcac2 if zero else 0xcac1, 0, len(block)//4096, 12+len(data)))
            dst.write(data)


def wifi_policy(system, vendor, extra_rules=b''):
    work = vendor.work
    inputs = []
    for fs, path in ((system, "/system/etc/selinux/plat_sepolicy.cil"),
                     (system, "/system/etc/selinux/mapping/29.0.cil"),
                     (vendor, "/etc/selinux/plat_pub_versioned.cil"),
                     (vendor, "/etc/selinux/vendor_sepolicy.cil")):
        inputs.append(readfile(fs.image, path, work / Path(path).name))
    with inputs[-1].open("ab") as target:
        if extra_rules:
            target.write(b"\n" + extra_rules)
        else:
            target.write(b"\n(allow hal_wifi_default hal_wifi_default (capability (setuid setgid)))\n")
    tools = work.parent / "h700-004/android-out/host/linux-x86/bin"
    policy = work / "precompiled_sepolicy"
    subprocess.run([tools / "secilc", "-m", "-M", "true", "-G", "-c", "30", "-f", "/dev/null",
                    "-o", policy, *inputs], check=True)
    permissive = subprocess.check_output([tools / "sepolicy-analyze", policy, "permissive"])
    require(not permissive.strip(), "Unexpected permissive domains")
    vendor.file("/etc/selinux/vendor_sepolicy.cil", inputs[-1])
    vendor.file("/etc/selinux/precompiled_sepolicy", policy)


def transplant(system, vendor):
    for path in ("/system/framework/wifi-service.rocsource.jar", "/system/product/app/webview/webview.apk",
                 "/system/app/LeanKeyboard/LeanKeyboard.apk", "/system/bin/rgsp-navigation-defaults.sh",
                 "/system/bin/roc-default-home.sh"):
        system.file(path)
    system.remove("/system/framework/wifi-service.rocsource.jar.prof")
    system.remove("/system/product/app/webview/oat")
    system.remove("/system/product/priv-app/Launcher3QuickStep")
    for arch in ("arm", "arm64"):
        for extension in ("odex", "vdex", "art"):
            system.remove(f"/system/framework/oat/{arch}/wifi-service.rocsource.{extension}")
    for path in ("/bin/hw/wpa_supplicant", "/etc/wifi/wpa_supplicant_overlay.conf",
                 "/lib64/libawh265soft.so", "/lib64/libawvp9soft.so", "/lib64/libawwmv12soft.so",
                 "/etc/media_codecs.xml"):
        vendor.file(path)
    official = readfile(vendor.image, "/ueventd.rc", vendor.work / "ueventd.rc")
    donor = readfile(vendor.donor, "/ueventd.rc", vendor.work / "donor.rc")
    cedar = [line for line in donor.read_bytes().splitlines() if line.split()[:1] == [b"/dev/cedar_dev"]]
    require(len(cedar) == 1, "Unexpected cedar device definition")
    lines = [line for line in official.read_bytes().splitlines() if line.split()[:1] != [b"/dev/cedar_dev"]]
    official.write_bytes(b"\n".join(lines + cedar) + b"\n")
    vendor.file("/ueventd.rc", official)
    require(sha(readfile(system.image, NAV, system.work / "stock-navigation.apk")) == STOCK_NAV, "Stock mouse changed")
    wifi_policy(system, vendor)
    system.finish()
    vendor.finish()


def build(source, receipt, donor, stock, compatible, rooted, apk, output, work_root):
    require(sha(donor) == DONOR_SHA, "Unexpected patch5 donor")
    require(not output.exists(), "Choose a new publication directory")
    work = Path(tempfile.mkdtemp(dir=work_root, prefix="roc-user-patch5-"))
    print("PATCH5_WORK=" + str(work), flush=True)
    systems = {}
    with gzip.open(donor, "rb") as reader:
        reader.seek(155189248)
        compatible, rooted = recovery_pair(stock, reader.read(len(stock)), compatible, rooted)
        for name in ("system", "vendor"):
            path = work / (name + ".donor")
            offset, size = RANGES[name]
            reader.seek(offset)
            extract(reader, path, size)
            base = work_root / "official004-fine" / (name + ".raw")
            if not base.exists():
                base = work / (name + ".base")
                with gzip.open(source, "rb") as original:
                    original.seek(offset)
                    extract(original, base, size)
            require(sha(base) == receipt["ranges"][name], "Wrong official partition " + name)
            systems[name] = Filesystem(base, path, work, name)
    transplant(systems["system"], systems["vendor"])
    partitions = {k: fs.image for k, fs in systems.items()}
    partitions["userdata"] = seed_userdata(source, work, apk, APK_SHA256, patch5=True)
    output.parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(dir=output.parent, prefix=".roc-patch5-card-"))
    image = stage / "ROC_OS_ARM64_0.0.4_User_Patch5_StockMouse_Magisk31.img.gz"
    expected = dict(receipt["ranges"])
    with gzip.open(source, "rb") as reader, gzip.open(image, "xb", compresslevel=1) as writer:
        prefix = reader.read(RANGES["prefix"][1])
        require(prefix.endswith(stock), "Unexpected official boot")
        prefix = prefix[:-len(stock)] + rooted
        expected["prefix"] = hashlib.sha256(prefix).hexdigest()
        writer.write(prefix)
        for name, path in partitions.items():
            size = RANGES[name][1]
            require(path.stat().st_size == size and reader.tell() == RANGES[name][0], "Partition layout mismatch")
            reader.seek(size, 1)
            with path.open("rb") as replacement:
                digest = hashlib.sha256()
                while data := replacement.read(4*MIB):
                    digest.update(data)
                    writer.write(data)
                expected[name] = digest.hexdigest()
        while data := reader.read(4*MIB):
            writer.write(data)
    with gzip.open(image, "rb") as reader:
        check = stream_ranges(reader)
    require(check["ranges"] == expected and verify_gpt(check["head"], check["tail"]) == receipt["gpt"], "Card readback failed")
    for name in systems:
        sparse(partitions[name], work / (name + ".img"))
    update = stage / "roc-update.zip"
    package_tf2(work, update, expected)
    (stage / "SHA256SUMS").write_text("".join(f"{sha(p)}  {p.name}\n" for p in (image, update)))
    (stage / "result.json").write_text(json.dumps(dict(ranges=expected, raw_sha256=check["sha256"],
        base=receipt["sha256"], donor=DONOR_SHA, navigation=STOCK_NAV, bluetooth="pending",
        hardware_tested=False, changed={k:v.changed for k,v in systems.items()}), indent=2))
    stage.rename(output)
    print("PATCH5_CARD_READY=" + str(output / image.name), flush=True)
