"""Verify the rebuilt user partitions and publish a recovery-format TF2 test package."""
import argparse
import hashlib
import json
import re
import subprocess
import tempfile
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

from android_sparse_to_raw import convert
from h700_patch5_fs import present, readfile
from h700_patch5_update import package_tf2
from verify_002 import RANGES, constrained, require, sha


def publish(source, output):
    constrained()
    require(not output.exists(), "Choose a fresh test package directory")
    product = source.parent / "android-out/target/product/roc_os_source64"
    receipt = json.loads((product / "public-build.json").read_text())
    manifest = Path(__file__).resolve().parents[2] / "build-support/public/source-manifest.json"
    require(receipt["passed"] and receipt["product"] == "roc_os_release_candidate-user"
            and receipt["source_manifest_sha256"] == sha(manifest), "Wrong user build receipt")
    stage = Path(tempfile.mkdtemp(dir=output.parent, prefix=".patch5-user-tf2-"))
    with tempfile.TemporaryDirectory(dir=source.parent.parent) as folder:
        work = Path(folder)
        hashes = {}
        for name in ("system", "vendor"):
            image = product / (name + ".img")
            require(sha(image) == receipt["images"][name + ".img"], "Changed build image")
            raw = work / name
            convert(image, raw)
            require(raw.stat().st_size == RANGES[name][1], "Unexpected GPT target size")
            subprocess.run(["/usr/sbin/e2fsck", "-fn", raw], check=True)
            hashes[name] = sha(raw)
        system, vendor = work / "system", work / "vendor"
        props = {}
        for path in ("/default.prop", "/system/etc/prop.default", "/system/build.prop"):
            if present(system, path):
                text = readfile(system, path, work / "prop").read_text()
                props.update(dict(l.split("=", 1) for l in text.splitlines() if "=" in l and not l.startswith("#")))
        expected = {"ro.build.type":"user", "ro.secure":"1", "ro.adb.secure":"1", "ro.debuggable":"0",
                    "persist.vendor.bluetooth_port":"/dev/ttyS1", "persist.vendor.bluetooth_vendor":"realtek"}
        require(all(props.get(k) == v for k,v in expected.items()), "Wrong release or UART properties")
        sdk = source / "prebuilts/sdk/tools/linux"
        java = source / "prebuilts/jdk/jdk9/linux-x86/bin/java"
        def signer(path):
            log = subprocess.check_output([java, "-jar", sdk/"lib/apksigner.jar", "verify","--print-certs",path], text=True)
            matches = re.findall(r"^Signer #1 certificate SHA-256 digest: ([0-9a-f]{64})$",log,re.M)
            require(len(matches)==1,"Invalid APK signer")
            return matches[0]
        fw = readfile(system,"/system/framework/framework-res.apk",work/"framework.apk")
        bt = readfile(system,"/system/priv-app/Bluetooth/Bluetooth.apk",work/"bt.apk")
        cert = source / "device/roc/roc_os_release_candidate/.private-signing/platform.x509.pem"
        platform = hashlib.sha256(subprocess.check_output(["openssl","x509","-in",cert,"-outform","DER"])).hexdigest()
        require(signer(fw) == signer(bt) == platform,"Platform signing mismatch")
        badging = subprocess.check_output([sdk/"bin/aapt","dump","badging",bt],text=True)
        require(badging.startswith("package: name='com.android.bluetooth'") and
                "android.permission.BLUETOOTH_STACK" in badging, "Unexpected Bluetooth APK")
        require(not present(system,"/system/app/Bluetooth/Bluetooth.apk"),"Duplicate Bluetooth APK")
        grants = ET.parse(readfile(system,"/system/etc/permissions/privapp-permissions-platform.xml",work/"permissions.xml"))
        require(grants.find("privapp-permissions[@package='com.android.bluetooth']/permission[@name='android.permission.BLUETOOTH_PRIVILEGED']") is not None,
                "Missing Bluetooth privileged-permission allowlist")
        labels = ET.parse(readfile(system,"/system/etc/selinux/plat_mac_permissions.xml",work/"mac.xml"))
        require(any(hashlib.sha256(bytes.fromhex(row.get("signature",""))).hexdigest()==platform
                    and row.find("seinfo[@value='platform']") is not None for row in labels.findall("signer")),
                "Bluetooth signer has no platform SELinux assignment")
        for path in ("/system/lib64/libbluetooth_jni.so","/system/lib64/libbluetooth.so",
                     "/system/app/LeanKeyboard/LeanKeyboard.apk","/system/app/ROCNavigation/ROCNavigation.apk"):
            require(present(system,path),"Missing "+path)
        for path in ("/bin/hw/android.hardware.bluetooth@1.0-service","/etc/init/android.hardware.bluetooth@1.0-service.rc",
                     "/lib/hw/android.hardware.bluetooth@1.0-impl.so","/lib64/hw/android.hardware.bluetooth@1.0-impl.so",
                     "/lib64/libbt-vendor.so","/etc/permissions/android.hardware.bluetooth_le.xml",
                     "/etc/permissions/android.hardware.bluetooth.xml","/etc/firmware/rtl8821cs_fw",
                     "/etc/firmware/rtl8821cs_config","/etc/bluetooth/rtkbt.conf"):
            require(present(vendor,path),"Missing "+path)
        vintf = ET.parse(readfile(vendor,"/etc/vintf/manifest.xml",work/"manifest.xml"))
        require(vintf.find("hal[name='android.hardware.bluetooth']/interface[name='IBluetoothHci']/instance").text=="default","Bluetooth VINTF missing")
        rc = readfile(vendor,"/etc/init/roc-bt.rc",work/"init.rc").read_text()
        require("/sys/fs/selinux/enforce" not in rc,"Permissive init configuration")
        policy = readfile(vendor,"/etc/selinux/precompiled_sepolicy",work/"policy")
        analyzer = source.parent/"android-out/host/linux-x86/bin/sepolicy-analyze"
        require(not subprocess.check_output([analyzer,policy,"permissive"]).strip(),"Permissive policy")
        web = readfile(system,"/system/product/app/webview/webview.apk",work/"web.apk")
        meta = subprocess.check_output([sdk/"bin/aapt","dump","badging",web],text=True)
        require("versionName='153." in meta, "WebView version changed")
        package_tf2(product,stage/"roc-update.zip",hashes)
    (stage/"SHA256SUMS").write_text(sha(stage/"roc-update.zip")+"  roc-update.zip\n")
    (stage/"result.json").write_text(json.dumps(dict(product=receipt["product"],platform_sha256=platform,
        properties=expected,images=receipt["images"],raw_sha256=hashes,hardware_tested=False,
        userdata_migration_tested=False),indent=2))
    stage.rename(output)
    print("USER_TF2_READY="+str(output/"roc-update.zip"),flush=True)


if __name__ == "__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("source",type=Path)
    parser.add_argument("output",type=Path)
    args=parser.parse_args()
    publish(args.source,args.output)
