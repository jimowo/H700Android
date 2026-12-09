"""Build a TF2 HAL integration candidate on the released user patch5 partitions."""
import argparse
import gzip
import json
import re
import subprocess
import zipfile
from pathlib import Path
import tempfile
import xml.etree.ElementTree as ET

from h700_patch5_card import DONOR_SHA, extract, sparse, wifi_policy
from h700_patch5_fs import Filesystem, listing, readfile
from h700_patch5_update import package_tf2
from verify_002 import RANGES, constrained, require, sha

ROOT = Path(__file__).resolve().parents[2]
OVERLAY = ROOT / "build-support/public/overlay/device/roc/rgsp"
BASE = {"system": "818e25961fcf57462ea83294352010d48221b4cf1039fd9526aad7412e06b292",
        "vendor": "ce5d21a45e740240c1fc3486814b223faa9510f1c4a72e3299cd21929c3afdae"}
RULES = b"""(allow hal_bluetooth_default hci_attach_dev_29_0 (chr_file (ioctl read write getattr open)))
(allow hal_bluetooth_default sysfs_bluetooth_writable_29_0 (file (read write getattr open)))
"""


def install_bluetooth(system, vendor):
    for arch in ("lib", "lib64"):
        for leaf in listing(system.donor, "/system/" + arch):
            if leaf.startswith(("libbluetooth", "android.hardware.bluetooth")) and leaf.endswith(".so"):
                system.file("/system/" + arch + "/" + leaf)
        vendor.file("/" + arch + "/hw/android.hardware.bluetooth@1.0-impl.so")
        vendor.file("/" + arch + "/libbt-vendor.so")
    for leaf in ("bt_did.conf", "bt_stack.conf"):
        system.file("/system/etc/bluetooth/" + leaf)
    for path in ("/bin/hw/android.hardware.bluetooth@1.0-service",
                 "/etc/init/android.hardware.bluetooth@1.0-service.rc", "/etc/bluetooth/rtkbt.conf",
                 "/etc/firmware/rtl8821cs_config", "/etc/firmware/rtl8821cs_fw"):
        vendor.file(path)
    vendor.file("/etc/init/roc-bt.rc", OVERLAY / "roc-bt.rc")
    # Only the RTL UART is used on this target. The BSP init handles other SoCs too.
    props = readfile(system.image, "/system/build.prop", system.work / "build.prop")
    keys = {"persist.vendor.bluetooth_port", "persist.vendor.bluetooth_vendor", "ro.bt.bdaddr_path"}
    donor = readfile(system.donor, "/system/build.prop", system.work / "donor.prop")
    values = [line for line in donor.read_text().splitlines() if line.split("=")[0] in keys]
    require(len(values) == len(keys), "Missing Bluetooth properties")
    lines = [line for line in props.read_text().splitlines() if line.split("=")[0] not in keys]
    props.write_text("\n".join(lines + values) + "\n")
    system.file("/system/build.prop", props)
    manifest = readfile(vendor.image, "/etc/vintf/manifest.xml", vendor.work / "manifest.xml")
    tree = ET.parse(manifest)
    name = "hal[name='android.hardware.bluetooth']"
    hal = ET.parse(OVERLAY / "manifest.xml").find(name)
    require(hal is not None and tree.find(name) is None, "Unexpected Bluetooth VINTF declaration")
    tree.getroot().append(hal)
    tree.write(manifest, encoding="utf-8", xml_declaration=True)
    vendor.file("/etc/vintf/manifest.xml", manifest)
    wifi_policy(system, vendor, RULES)


def install_signed_service(system, vendor, apk, android):
    java = android / "prebuilts/jdk/jdk9/linux-x86/bin/java"
    sdk = android / "prebuilts/sdk/tools/linux"
    def signer(path):
        info = subprocess.check_output([java, "-jar", sdk / "lib/apksigner.jar", "verify",
                                        "--print-certs", path], text=True)
        return re.findall(r"^Signer #\d+ certificate SHA-256 digest: ([a-f0-9]{64})$", info, re.M)
    framework = readfile(system.image, "/system/framework/framework-res.apk", system.work / "framework.apk")
    require(signer(apk) == signer(framework) == ["fc30e834b3c2914a0646d0b46c4faaa045aa8d46189950012555a5f2c36745c9"],
            "Bluetooth APK lacks the stock platform signature")
    info = subprocess.check_output([sdk / "bin/aapt", "dump", "badging", apk], text=True)
    require(info.startswith("package: name='com.android.bluetooth'") and
            "android.permission.BLUETOOTH_STACK" in info, "Unexpected Bluetooth package")
    with zipfile.ZipFile(apk) as archive:
        require("classes.dex" in archive.namelist(), "Bluetooth APK requires external dex")
    system.file("/system/priv-app/Bluetooth/Bluetooth.apk", apk)
    for feature in ("bluetooth", "bluetooth_le"):
        vendor.file("/etc/permissions/android.hardware." + feature + ".xml")


def main(args):
    constrained()
    require(not args.output.exists() and sha(args.donor) == DONOR_SHA, "Unexpected output or donor")
    work = Path(tempfile.mkdtemp(dir=args.base.parent, prefix="roc-bt-hal-"))
    files = {}
    with gzip.open(args.donor, "rb") as reader:
        for name, digest in BASE.items():
            original = args.base / (name + ".ext4")
            require(sha(original) == digest, "Wrong user patch5 " + name)
            donor = work / (name + ".donor")
            offset, size = RANGES[name]
            reader.seek(offset)
            extract(reader, donor, size)
            files[name] = Filesystem(original, donor, work, name)
    install_bluetooth(files["system"], files["vendor"])
    if args.bluetooth_apk:
        install_signed_service(files["system"], files["vendor"], args.bluetooth_apk,
                               work.parent / "h700-004/android")
    raw = {}
    for name, fs in files.items():
        fs.finish()
        raw[name] = sha(fs.image)
        sparse(fs.image, work / (name + ".img"))
    stage = Path(tempfile.mkdtemp(dir=args.output.parent, prefix=".bt-hal-tf2-"))
    package_tf2(work, stage / "roc-update.zip", raw)
    (stage / "result.json").write_text(json.dumps(dict(status=("signed service and HAL; untested" if args.bluetooth_apk else "HAL only; Android Bluetooth service APK missing"),
        raw_sha256=raw, hardware_tested=False, changed={k:v.changed for k,v in files.items()}), indent=2))
    (stage / "SHA256SUMS").write_text(sha(stage / "roc-update.zip") + "  roc-update.zip\n")
    stage.rename(args.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    for name in ("base","donor","output"):
        parser.add_argument("--"+name, type=Path, required=True)
    parser.add_argument("--bluetooth-apk", type=Path)
    main(parser.parse_args())
