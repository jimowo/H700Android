"""Adapt an official Magisk 31.1 patch of the release 0.0.4 H700 boot."""

import gzip
import hashlib
import io
import lzma
import struct
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from patch_ramdisk import emit, parse
from h700_manual_selector_twelve import align, parts, require, sha


STOCK_SHA256 = '67a2b4ecc731ccf8263990face53fdf5b0825e4f6f531162e77c7584dabbdfbb'
APK_SHA256 = '89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7'
# Magisk v31.1 ARM64 on the stock boot, preserving verity, with force-encryption
# preservation and recovery mode off. The digest covers the sorted newc entries
# (names, types, permissions, ownership, link counts, device numbers and data).
# Magisk's newc writer gives each of these single-link entries its own inode.
PATCH_CPIO_SHA256 = '8b37925b9180c03ddefa1ffb65c7284d472e08f134e17810e56b67e231da48d9'
PATCH_RAMDISK_SLOT = 5339323
BACKUP_INIT = '.backup/init.xz'
CONFIG = '.backup/.magisk'
SWITCH_ROOT = b'exec /bin/busybox switch_root /android-root /init selinux_setup\n'
SYNC = b'sync\n# Do not carry old devtmpfs'


def replace_once(data, old, new):
    require(data.count(old) == 1, f'Expected one occurrence of {old!r}')
    return data.replace(old, new, 1)


def adapted_init(original):
    fragment = Path(__file__).with_name('h700_magisk_handoff.sh').read_bytes()
    require(fragment.endswith(b'\n') and b'\r' not in fragment, 'Handoff fragment must use LF')
    require(b'ROC_NEXT_INIT' not in original, 'Duplicate Magisk handoff')
    script = replace_once(original, SYNC, fragment + b'\n' + SYNC)
    return replace_once(script, SWITCH_ROOT, SWITCH_ROOT.replace(b'/init ', b'"$ROC_NEXT_INIT" '))


def boot_id(components, ramdisk):
    # v2 hashes the second and recovery DTBO size words even when both are zero.
    digest = hashlib.sha1()
    for payload in (components['kernel']['data'], ramdisk, b'', b'', components['dtb']['data']):
        digest.update(payload)
        digest.update(struct.pack('<I', len(payload)))
    return digest.digest().ljust(32, b'\0')


def ramdisk_entries(components):
    with gzip.GzipFile(fileobj=io.BytesIO(components['ramdisk']['data'])) as archive:
        raw = archive.read(16 * 1024**2 + 1)
    require(len(raw) <= 16 * 1024**2, 'Unexpected expanded ramdisk size')
    entries = parse(raw)
    require(len({entry['name'] for entry in entries}) == len(entries), 'Duplicate CPIO names')
    require(b''.join(emit(entry) for entry in entries) == raw, 'Unexpected input CPIO encoding')
    return entries


def with_entries(boot, components, entries, replacements):
    require(components['second']['bytes'] == 0, 'Unexpected second-stage payload')
    names = {entry['name'] for entry in entries}
    require(replacements.keys() <= names, 'Missing member to replace')
    updated = [dict(entry, data=replacements.get(entry['name'], entry['data'])) for entry in entries]
    raw = b''.join(emit(entry) for entry in updated)
    # Preserve the declared size and DTB offset. Linux initramfs permits NUL
    # padding after a compressed archive. zlib emits an RFC 1952 stream with mtime 0.
    compressor = zlib.compressobj(level=9, wbits=31, memLevel=7)
    compressed = compressor.compress(raw) + compressor.flush()
    begin = components['ramdisk']['offset']
    size = components['ramdisk']['bytes']
    require(len(compressed) <= size, f'Ramdisk exceeds original {size}-byte slot')
    ramdisk = compressed.ljust(size, b'\0')
    candidate = bytearray(boot)
    candidate[begin:begin + size] = ramdisk
    candidate[576:608] = boot_id(components, ramdisk)
    result = bytes(candidate)
    rebuilt = parts(result)
    require(result[:576] == boot[:576] and result[608:begin] == boot[608:begin]
            and result[begin + size:] == boot[begin + size:], 'Bytes outside ramdisk and ID changed')
    require(sha(rebuilt['kernel']['data']) == sha(components['kernel']['data'])
            and sha(rebuilt['dtb']['data']) == sha(components['dtb']['data']), 'Kernel or DTB changed')
    require(result[576:608] == boot_id(rebuilt, rebuilt['ramdisk']['data']), 'Invalid v2 boot ID')
    require(ramdisk_entries(rebuilt) == updated, 'CPIO payload or metadata changed during repack')
    return result


def make_compatible_stock(stock: bytes) -> bytes:
    require(sha(stock) == STOCK_SHA256, 'Stock 0.0.4 boot hash mismatch')
    components = parts(stock)
    entries = ramdisk_entries(components)
    init = next(entry['data'] for entry in entries if entry['name'] == 'init')
    return with_entries(stock, components, entries, {'init': adapted_init(init)})


def canonical_patch(stock, patched):
    """Verify the public patch contents independently of gzip and cpio timestamps."""
    components = parts(patched)
    ramdisk = components['ramdisk']
    dtb = components['dtb']
    start = ramdisk['offset']
    require(patched[:16] == stock[:16] and patched[20:576] == stock[20:576]
            and patched[608:start] == stock[608:start],
            'Patch changed the stock boot header, kernel or command line')
    end = dtb['offset'] + dtb['bytes']
    require(dtb['data'] == parts(stock)['dtb']['data']
            and not any(patched[start + ramdisk['bytes']:dtb['offset']])
            and patched.count(0, end) == len(patched) - end,
            'Patch changed the stock DTB or contains unexpected trailing data')
    require(patched[576:608] == boot_id(components, ramdisk['data']), 'Invalid patched boot ID')

    entries = ramdisk_entries(components)
    ordered = sorted(entries[:-1], key=lambda e: e['name']) + entries[-1:]
    fingerprint = hashlib.sha256()
    for entry in ordered:
        fingerprint.update(emit(dict(entry, ino=0, mtime=0)))
    require(fingerprint.hexdigest() == PATCH_CPIO_SHA256,
            'Unexpected Magisk payload or options; use the documented v31.1 ARM64 stock boot patch')
    canonical = [dict(entry, ino=300000 + i, mtime=0) for i, entry in enumerate(ordered)]

    # Reuse the tested slot and DTB alignment even if the supplied gzip used
    # a different compression level. Magisk zero-fills its unused image tail.
    template = bytearray(len(stock))
    template[:start] = stock[:start]
    struct.pack_into('<I', template, 16, PATCH_RAMDISK_SLOT)
    dtb_start = start + align(PATCH_RAMDISK_SLOT)
    template[dtb_start:dtb_start + dtb['bytes']] = dtb['data']
    return template, canonical


def make_boot_pair(stock: bytes, patched: bytes, apk: bytes) -> tuple[bytes, bytes]:
    """Return the compatible pristine image and the matching Magisk image."""
    require(sha(apk) == APK_SHA256, 'Official Magisk 31.1 APK hash mismatch')
    compatible = make_compatible_stock(stock)
    template, entries = canonical_patch(stock, patched)
    data = {entry['name']: entry['data'] for entry in entries}
    original = lzma.decompress(data[BACKUP_INIT])
    pristine_entries = ramdisk_entries(parts(stock))
    require(original == next(row['data'] for row in pristine_entries if row['name'] == 'init'),
            'Magisk backup does not restore the stock H700 init')
    script = adapted_init(original)
    # Match Magisk's embedded XZ decoder (CRC32) and keep a reversible
    # unpatched init whose behavior does not depend on Magisk being present.
    backup = lzma.compress(script, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32)
    require(lzma.decompress(backup) == script, 'Cannot recover compatible init')
    source_line = b'SHA1=' + hashlib.sha1(stock).hexdigest().encode('ascii') + b'\n'
    base_line = b'SHA1=' + hashlib.sha1(compatible).hexdigest().encode('ascii') + b'\n'
    config = replace_once(data[CONFIG], source_line, base_line)
    return compatible, with_entries(template, parts(template), entries, {BACKUP_INIT: backup, CONFIG: config})


def make_boot(stock: bytes, patched: bytes, apk: bytes) -> bytes:
    return make_boot_pair(stock, patched, apk)[1]
