"""Install the signed Magisk manager as an ordinary ARM64 Android 10 system app."""

import hashlib
import os
from pathlib import Path
import shutil
import stat
import tempfile
import zipfile

from package_002 import debugfs, extract_tree, install, metadata, regular, run, sha, tree_delta
from verify_h700_navigation_test6 import metadata_inventory


APP = '/system/app/Magisk'
APK = APP + '/Magisk.apk'
LIB = APP + '/lib/arm64'
APK_SHA256 = '89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7'
# Verified on the pinned v31.1 release APK with apksigner at API 29 (v2, single signer).
SIGNER_SHA256 = 'b4cb83b4dad99f997dbe872f013aa16c14eec41d167021f371f7e1330f273ee6'
NATIVE = ('libbootctl.so', 'libbusybox.so', 'libinit-ld.so', 'libmagisk.so',
          'libmagiskboot.so', 'libmagiskinit.so', 'libmagiskpolicy.so')
SYSTEM_LABEL = 'u:object_r:system_file:s0'


def _inventory(image):
    # Use the release verifier for every original file, directory and link. Keep
    # only one extracted tree at a time and get owners/labels from ext4 itself.
    with tempfile.TemporaryDirectory(prefix='h700-magisk-verify-', dir='/tmp') as scratch:
        work = Path(scratch)
        paths = extract_tree(image, work / 'root')
        attrs = metadata_inventory(image, paths, work, 'system', lambda argv, label: run(argv))
        for path, row in paths.items():
            row.update(attrs[path])
        return paths


def with_manager(base_raw: Path, output_raw: Path, apk_path: Path) -> dict:
    """Create a new ext4 image. Publish only after a complete filesystem comparison."""
    base = regular(base_raw).absolute()
    apk = regular(apk_path).absolute()
    target = Path(output_raw).absolute()
    if os.path.lexists(target):
        raise FileExistsError(target)
    if sha(apk) != APK_SHA256:
        raise ValueError('Expected the byte-exact original Magisk v31.1 release APK')

    run(['/usr/sbin/e2fsck', '-f', '-n', base])
    before = _inventory(base)
    if APP in before:
        raise ValueError('Manager installation path is already occupied')
    directory = {'kind': 'directory', 'mode': '0755', 'uid': 0, 'gid': 0, 'selinux': SYSTEM_LABEL}
    apk_meta = dict(directory, kind='regular', mode='0644')
    lib_meta = dict(directory, kind='regular')
    if metadata(base, '/system/app/ROCNavigation') != directory:
        raise ValueError('Unexpected Android system app directory metadata')

    # A private staging file on the destination filesystem allows an atomic,
    # no-replace publication. A failed candidate remains separate from target.
    stage = Path(tempfile.mkdtemp(prefix='.h700-magisk-system-', dir=target.parent))
    candidate = stage / 'system.ext4'
    run(['cp', '--reflink=auto', '--sparse=always', '--', base, candidate])
    if os.path.samefile(candidate, base):
        raise ValueError('Expected an independent system image')
    candidate.chmod(stat.S_IMODE(candidate.stat().st_mode) | stat.S_IWUSR)
    directories = [APP, APP + '/lib', LIB]
    hashes = {APK: APK_SHA256}
    with tempfile.TemporaryDirectory(prefix='h700-magisk-app-', dir='/tmp') as scratch:
        work = Path(scratch)
        label = work / 'label'
        label.write_bytes(SYSTEM_LABEL.encode('ascii') + b'\0')
        for name in directories:
            debugfs(candidate, 'mkdir ' + name, writable=True)
            for field, value in [('mode', '040755'), ('uid', '0'), ('gid', '0')]:
                debugfs(candidate, f'set_inode_field {name} {field} {value}', writable=True)
            debugfs(candidate, f'ea_set -f {label} {name} security.selinux', writable=True)
            if metadata(candidate, name) != directory:
                raise ValueError('Incorrect directory metadata: ' + name)

        # debugfs receives its file names in a command string. Stage under a
        # simple path so input file names may safely contain spaces or quotes.
        staged_apk = work / 'Magisk.apk'
        shutil.copyfile(apk, staged_apk)
        if sha(staged_apk) != APK_SHA256:
            raise ValueError('Source APK changed while staging')
        install(candidate, staged_apk, APK, apk_meta, work)

        # PackageManager skips extraction for preloaded system applications.
        # Magisk executes tools from ApplicationInfo.nativeLibraryDir.
        with zipfile.ZipFile(staged_apk) as archive:
            for leaf in NATIVE:
                data = archive.read('lib/arm64-v8a/' + leaf)
                local = work / leaf
                local.write_bytes(data)
                dest = LIB + '/' + leaf
                install(candidate, local, dest, lib_meta, work)
                hashes[dest] = hashlib.sha256(data).hexdigest()

    run(['/usr/sbin/e2fsck', '-f', '-n', candidate])
    after = _inventory(candidate)
    expected = {'added': sorted([*directories, *hashes]), 'removed': [], 'changed': []}
    delta = tree_delta(before, after)
    if delta != expected:
        raise ValueError('Unexpected system filesystem delta: ' + str(delta))
    for path, expected_sha in hashes.items():
        if after[path]['sha256'] != expected_sha:
            raise ValueError('Installed file differs from the signed release: ' + path)
    if candidate.stat().st_size != base.stat().st_size:
        raise ValueError('System partition size changed')

    report = {
        'apk_path': APK, 'apk_sha256': APK_SHA256, 'signer_cert_sha256': SIGNER_SHA256,
        'version_code': 31100, 'package': 'com.topjohnwu.magisk',
        'native_directory': LIB, 'installed_file_sha256': hashes,
        'unchanged_original_nodes': len(before), 'filesystem_delta': delta,
        'readonly_fsck_passed': True,
    }
    os.link(candidate, target)
    candidate.unlink()
    stage.rmdir()
    return report
