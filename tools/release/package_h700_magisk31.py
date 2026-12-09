"""Package Magisk 31.1 with the official ROC OS 0.0.4 card and original mouse controls."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile

from h700_firstboot import seed_userdata
from h700_magisk_boot import APK_SHA256, STOCK_SHA256, make_boot_pair
from verify_002 import (RANGES, RAW_BYTES, constrained, json_write, regular, require, sha,
                        stream_ranges, verify_gpt)


BASE_RECEIPT = Path(__file__).resolve().parents[2] / 'docs/baselines/roc-os-004-20261122/verify-result.json'
BOOT_OFFSET = 155189248
BOOT_BYTES = 67108864
STOCK_NAME = 'boot-stock-0.0.4.img'
COMPATIBLE_NAME = 'boot-0.0.4-compatible-unrooted.img'
BOOT_NAME = 'boot-0.0.4-magisk31-v2.img'
CARD_NAME = 'ROC_OS_ARM64_0.0.4_StockMouse_Magisk31_FirstBoot.img.gz'
CHUNK = 4 * 1024**2


def publish_boot(output, boot, compatible, stock, patched_sha):
    artifacts = {BOOT_NAME: boot, COMPATIBLE_NAME: compatible, STOCK_NAME: stock}
    hashes = {BOOT_NAME: hashlib.sha256(boot).hexdigest(),
              COMPATIBLE_NAME: hashlib.sha256(compatible).hexdigest(), STOCK_NAME: STOCK_SHA256}
    require(all(len(item) == BOOT_BYTES for item in artifacts.values())
            and len(set(hashes.values())) == 3 and patched_sha not in hashes.values(),
            'Unexpected new boot or rollback images')
    checksums = ''.join(f'{checksum}  {name}\n' for name, checksum in hashes.items())
    boot_report = {
        'artifact': BOOT_NAME, 'sha256': hashes[BOOT_NAME],
        'stock_boot': STOCK_NAME, 'stock_boot_sha256': STOCK_SHA256,
        'compatible_stock_boot': COMPATIBLE_NAME, 'compatible_stock_boot_sha256': hashes[COMPATIBLE_NAME],
        'compatible_stock_boot_sha1': hashlib.sha1(compatible).hexdigest(),
        'user_patched_boot_sha256': patched_sha, 'magisk_apk_sha256': APK_SHA256,
    }
    if os.path.lexists(output):
        # A failed card pack can resume using exactly the boot files already published.
        directory = output / 'boot'
        require(output.is_dir() and not output.is_symlink() and not directory.is_symlink()
                and directory.is_dir(), 'Choose a new output directory')
        for name, checksum in hashes.items():
            require(sha(directory / name) == checksum, 'Existing boot output differs: ' + name)
        require(regular(directory / 'SHA256SUMS').read_text() == checksums, 'Existing boot checksums differ')
        require(json.loads(regular(directory / 'result.json').read_bytes()) == boot_report,
                'Existing boot receipt differs')
    else:
        output.parent.mkdir(parents=True, exist_ok=True)
        stage = Path(tempfile.mkdtemp(prefix='.' + output.name + '-boot-', dir=output.parent))
        directory = stage / 'boot'
        directory.mkdir()
        for name, data in artifacts.items():
            with (directory / name).open('xb') as writer:
                writer.write(data)
                writer.flush()
                os.fsync(writer.fileno())
            require(sha(directory / name) == hashes[name], 'Boot readback mismatch: ' + name)
        (directory / 'SHA256SUMS').write_text(checksums, encoding='ascii')
        json_write(directory / 'result.json', boot_report)
        stage.rename(output)
    print('BOOT_READY=' + str(output / 'boot' / BOOT_NAME), flush=True)
    print('BOOT_SHA256=' + hashes[BOOT_NAME], flush=True)
    return boot_report


def write_card(image, source, receipt, stock, boot, userdata):
    # In this GPT the boot partition occupies the final 64 MiB of the prefix.
    require(RANGES['prefix'] == (0, BOOT_OFFSET + BOOT_BYTES), 'Unexpected prefix extent')
    with gzip.open(source, 'rb') as reader, image.open('xb') as target:
        with gzip.GzipFile(fileobj=target, filename='', mode='wb', mtime=0, compresslevel=1) as writer:
            prefix = reader.read(BOOT_OFFSET)
            require(len(prefix) == BOOT_OFFSET and reader.read(BOOT_BYTES) == stock,
                    'Base card does not contain the expected stock boot')
            before = hashlib.sha256(prefix)
            after = before.copy()
            before.update(stock)
            after.update(boot)
            require(before.hexdigest() == receipt['ranges']['prefix'], 'Wrong base prefix')
            expected_ranges = dict(receipt['ranges'], prefix=after.hexdigest())
            writer.write(prefix)
            writer.write(boot)
            del prefix
            total = BOOT_OFFSET + BOOT_BYTES
            data_start, data_size = RANGES['userdata']
            new_hash = hashlib.sha256()
            with userdata.open('rb') as replacement:
                for limit, replace in ((data_start, False), (data_start + data_size, True), (RAW_BYTES, False)):
                    while total < limit:
                        old = reader.read(min(CHUNK, limit - total))
                        require(old, 'Short base card')
                        new = replacement.read(len(old)) if replace else old
                        require(len(new) == len(old), 'Short replacement partition')
                        if replace:
                            new_hash.update(new)
                        before.update(old)
                        after.update(new)
                        writer.write(new)
                        total += len(old)
            expected_ranges['userdata'] = new_hash.hexdigest()
            require(not reader.read(1), 'Unexpected trailing card data')
            require(total == RAW_BYTES and before.hexdigest() == receipt['raw_sha256'], 'Base raw SHA-256 mismatch')
        target.flush()
        os.fsync(target.fileno())
    return after.hexdigest(), expected_ranges


def package(base_image, magisk_apk, patched_boot, output, work_root, boot_only=False, patch5_image=None):
    constrained()
    require(boot_only or not os.path.lexists(output / 'card'), 'Completed card directory already exists')
    source = regular(base_image)
    receipt = json.loads(regular(BASE_RECEIPT).read_bytes())
    require(receipt['passed'] is True and receipt['version'] == '0.0.4'
            and set(receipt['ranges']) == set(RANGES) and receipt['raw_bytes'] == RAW_BYTES
            and source.stat().st_size == receipt['bytes'] and sha(source) == receipt['sha256'],
            'Expected the official ROC OS 0.0.4 compressed card image')
    expected_boot = {'name': 'boot', 'offset': BOOT_OFFSET, 'bytes': BOOT_BYTES}
    require([row for row in receipt['gpt'] if row['name'] == 'boot'] == [expected_boot], 'Unexpected boot GPT')
    with gzip.open(source, 'rb') as reader:
        reader.seek(BOOT_OFFSET)
        stock = reader.read(BOOT_BYTES)
    require(hashlib.sha256(stock).hexdigest() == STOCK_SHA256, 'Wrong boot in official card image')
    patched_path = regular(patched_boot)
    require(0 < patched_path.stat().st_size <= BOOT_BYTES, 'Unexpected patched boot image size')
    patched = patched_path.read_bytes()
    patched_sha = hashlib.sha256(patched).hexdigest()
    apk_path = regular(magisk_apk)
    require(sha(apk_path) == APK_SHA256, 'Expected the official Magisk v31.1 APK')
    apk = apk_path.read_bytes()
    compatible, boot = make_boot_pair(stock, patched, apk)
    if patch5_image:
        from h700_patch5_card import DONOR_SHA, build
        if boot_only:
            from h700_patch5_boot import recovery_pair
            require(sha(regular(patch5_image)) == DONOR_SHA, 'Wrong recovery donor')
            with gzip.open(patch5_image, 'rb') as reader:
                reader.seek(BOOT_OFFSET)
                compatible, boot = recovery_pair(stock, reader.read(BOOT_BYTES), compatible, boot)
            return publish_boot(output, boot, compatible, stock, patched_sha)
        return build(source, receipt, patch5_image, stock, compatible, boot, apk_path, output, work_root)
    boot_report = publish_boot(output, boot, compatible, stock, patched_sha)
    del compatible, patched, apk
    if boot_only:
        return

    stage = Path(tempfile.mkdtemp(prefix='.' + output.name + '-card-', dir=output.parent))
    image = stage / CARD_NAME
    print('Packing card in ' + str(stage), flush=True)
    with tempfile.TemporaryDirectory(dir=work_root, prefix='roc-firstboot-') as temp:
        userdata = seed_userdata(source, Path(temp), apk_path, APK_SHA256)
        expected_sha, expected_ranges = write_card(image, source, receipt, stock, boot, userdata)
    print('Checking the full gzip, partition hashes and both GPTs', flush=True)
    with gzip.open(image, 'rb') as reader:
        actual = stream_ranges(reader)
    gpt = verify_gpt(actual.pop('head'), actual.pop('tail'))
    require(actual['bytes'] == RAW_BYTES and gpt == receipt['gpt'] and actual['ranges'] == expected_ranges
            and actual['sha256'] == expected_sha, 'Card readback mismatch')
    with gzip.open(image, 'rb') as reader:
        reader.seek(BOOT_OFFSET)
        require(reader.read(BOOT_BYTES) == boot, 'Boot in final image differs from standalone boot')
    compressed_sha = sha(image)
    (stage / 'SHA256SUMS').write_text(f'{compressed_sha}  {CARD_NAME}\n', encoding='ascii')
    json_write(stage / 'result.json', {
        'passed': True, 'artifact': CARD_NAME, 'bytes': image.stat().st_size, 'sha256': compressed_sha,
        'raw_bytes': actual['bytes'], 'raw_sha256': actual['sha256'], 'range_sha256': actual['ranges'],
        'gpt': gpt, 'base_image_sha256': receipt['sha256'], 'base_raw_sha256': receipt['raw_sha256'],
        'stock_boot_sha256': STOCK_SHA256, 'user_patched_boot_sha256': patched_sha,
        'boot_sha256': boot_report['sha256'], 'magisk_apk_sha256': APK_SHA256,
        'compatible_stock_boot_sha256': boot_report['compatible_stock_boot_sha256'],
        'compatible_stock_boot_sha1': boot_report['compatible_stock_boot_sha1'],
        'base_system_sha256': receipt['ranges']['system'], 'manager_installation': 'first boot via PackageManager',
        'outside_boot_and_userdata_identical_to_official_004': True, 'full_gzip_readback': True,
        'both_gpt_valid': True, 'hardware_boot_tested': False, 'magisk_daemon_or_su_tested': False,
    })
    manager = stage / 'Magisk-v31.1.apk'
    shutil.copyfile(apk_path, manager)
    require(sha(manager) == APK_SHA256, 'Manager APK copy mismatch')
    stage.rename(output / 'card')
    print('CARD_READY=' + str(output / 'card' / CARD_NAME), flush=True)
    print('CARD_SHA256=' + compressed_sha, flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base-image', type=Path, required=True, help='Official ROC OS 0.0.4 .img.gz')
    parser.add_argument('--magisk-apk', type=Path, required=True, help='Official Magisk v31.1 APK')
    parser.add_argument('--patched-boot', type=Path, required=True, help='Magisk-patched boot from the same release')
    parser.add_argument('--output', type=Path, required=True, help='New output directory or previous boot-only output')
    parser.add_argument('--work-root', type=Path, default=Path('/tmp'), help='Existing Linux ext4 scratch directory')
    parser.add_argument('--boot-only', action='store_true', help='Validate the inputs and only produce the boot images')
    parser.add_argument('--patch5-image', type=Path)
    args = parser.parse_args()
    package(args.base_image, args.magisk_apk, args.patched_boot, args.output, args.work_root, args.boot_only, args.patch5_image)
