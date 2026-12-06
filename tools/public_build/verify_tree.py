#!/usr/bin/env python3
"""Verify a prepared Android tree against source-manifest.json (drift guard).

Checks every managed file's sha256 and mode against the manifest, so any
in-tree edit that was not synced back to the overlay + manifest surfaces
immediately instead of at disaster-recovery time.

Usage:
    python3 tools/public_build/verify_tree.py --source /work/android
    python3 tools/public_build/verify_tree.py --source /work/android --fix-modes
"""
from pathlib import Path
import argparse
import hashlib
import json
import stat
import sys


def sha(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--repo', type=Path,
                    default=Path(__file__).resolve().parents[2],
                    help='fork repository root (default: this checkout)')
    ap.add_argument('--source', type=Path, required=True,
                    help='prepared Android tree root (e.g. /work/android)')
    ap.add_argument('--fix-modes', action='store_true',
                    help='chmod drifted files back to the manifest mode '
                         '(container umask 0666 writes are the usual cause)')
    args = ap.parse_args()
    repo = args.repo.resolve()
    tree = args.source.resolve()
    manifest = json.loads(
        (repo / 'build-support/public/source-manifest.json').read_text())

    bad = fixed = 0
    for entry in manifest['files']:
        path = tree / entry['path']
        if not path.exists():
            print(f'MISSING {entry["path"]}')
            bad += 1
            continue
        mode = stat.S_IMODE(path.stat().st_mode)
        if mode != entry['mode']:
            if args.fix_modes:
                path.chmod(entry['mode'])
                fixed += 1
            else:
                print(f'MODE {entry["path"]}: {oct(mode)} != {oct(entry["mode"])}')
                bad += 1
        if sha(path) != entry['sha256']:
            print(f'HASH {entry["path"]}')
            bad += 1

    total = len(manifest['files'])
    if bad == 0:
        note = f' ({fixed} mode(s) fixed)' if fixed else ''
        print(f'OK: all {total} managed files match the manifest{note}')
        return 0
    print(f'DRIFT: {bad} issue(s) across {total} managed files '
          f'(fix modes with --fix-modes; content drift needs overlay+manifest sync)',
          file=sys.stderr)
    return 1


if __name__ == '__main__':
    sys.exit(main())
