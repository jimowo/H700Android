"""Combine the verified patch5 recovery ramdisk with the H700 Magisk first stage."""
import gzip
import hashlib
import lzma
import struct
from pathlib import Path

from h700_magisk_boot import BACKUP_INIT, CONFIG, adapted_init, boot_id, replace_once
from h700_manual_selector_twelve import align, parts, require
from patch_ramdisk import parse, emit


def entries(image):
    return parse(gzip.decompress(parts(image)["ramdisk"]["data"]))


def rebuild(base, members):
    components = parts(base)
    require(components["second"]["bytes"] == 0, "Unsupported second boot stage")
    archive = gzip.compress(b"".join(emit(e) for e in members), compresslevel=9, mtime=0)
    start = components["ramdisk"]["offset"]
    dtb = components["dtb"]["data"]
    dtb_offset = start + align(len(archive))
    require(dtb_offset + len(dtb) <= len(base), "Recovery ramdisk exceeds boot partition")
    out = bytearray(len(base))
    out[:start] = base[:start]
    struct.pack_into("<I", out, 16, len(archive))
    out[start:start + len(archive)] = archive
    out[dtb_offset:dtb_offset + len(dtb)] = dtb
    out[576:608] = boot_id(components, archive)
    out = bytes(out)
    check = parts(out)
    require(check["kernel"]["data"] == components["kernel"]["data"] and check["dtb"]["data"] == dtb
            and entries(out) == members, "Integrated boot readback failed")
    return out


def recovery_pair(stock, donor, compatible, rooted):
    """Return a matched recovery-capable boot pair for Magisk backup/restore."""
    official, community = parts(stock), parts(donor)
    require(official["kernel"]["data"] == community["kernel"]["data"] and
            official["dtb"]["data"] == community["dtb"]["data"], "Recovery donor kernel or DTB differs")
    donor_tree = {e["name"]: e for e in entries(donor)}
    recovery = [entry for name, entry in donor_tree.items() if name == "recovery" or name.startswith("recovery/")]
    require({"recovery/start.sh", "recovery/bin/keycheck"} <= {e["name"] for e in recovery}, "Missing recovery entry")
    init = donor_tree["init"]["data"]
    require(init.index(b"TF1 is unavailable") < init.index(b"/recovery/bin/keycheck") < init.index(b"exec /bin/busybox switch_root"),
            "Unexpected recovery entry timing")
    require(hashlib.sha256(donor[:community["end"]]).hexdigest() ==
            "c239f4e63293a161605b77d468177101476bc567039546bb4bb7123eb9e0c554",
            "Recovery boot differs from published patch5")
    install_update = (Path(__file__).resolve().parents[1] / "rg35xxplus-recovery/user-update.sh").read_bytes()
    recovery = [dict(e, data=install_update) if e["name"] in ("recovery/update.sh", "recovery/install-update.sh") else e
                for e in recovery]
    init = replace_once(init, b"exec /bin/sh /recovery/start.sh", b'export ROC_TF1="$TF1"\n        exec /bin/sh /recovery/start.sh')
    adapted = adapted_init(init)
    def assemble(base, changes):
        members = entries(base)
        names = {e["name"] for e in members}
        require(not any(e["name"] in names for e in recovery) and changes.keys() <= names, "Ramdisk entry collision")
        members = [dict(e, data=changes.get(e["name"], e["data"])) for e in members]
        return rebuild(base, members[:-1] + recovery + members[-1:])
    clean = assemble(compatible, {"init": adapted})
    patched = {e["name"]: e["data"] for e in entries(rooted)}
    old = hashlib.sha1(compatible).hexdigest().encode()
    new = hashlib.sha1(clean).hexdigest().encode()
    conf = replace_once(patched[CONFIG], b"SHA1=" + old + b"\n", b"SHA1=" + new + b"\n")
    backup = lzma.compress(adapted, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32)
    return clean, assemble(rooted, {BACKUP_INIT: backup, CONFIG: conf})
