#!/usr/bin/env python3
"""Canonical writer / drift checker for build-support/public/source-manifest.json.

The manifest hash-locks every managed source file (path -> bytes, sha256, mode)
so builds are reproducible and in-tree edits cannot bypass review. It must be
edited ONLY through this tool: ad-hoc json.dumps reorders keys and changes
indentation, producing massive cosmetic diffs and splitting the two copies
(repo / build container) that must stay byte-identical.

Subcommands:
  set    Update one entry's bytes/sha256 from a local file.
         --manifest PATH --key device/roc/... --local-file PATH
  check  Verify the whole manifest against a prepared source tree (drift
         guard). Exit 1 on any mismatch. Same as verify_tree.py but
         self-contained.
         --manifest PATH --tree /work/android

Formatting contract: json.dumps(indent=2, ensure_ascii=False), keys in file
order, NO trailing newline. Do not change it without regenerating both copies.
"""
import argparse
import hashlib
import json
import sys


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def dump(manifest, path):
    # Formatting contract - keep in sync with the docstring.
    text = json.dumps(manifest, indent=2, ensure_ascii=False)
    with open(path, 'w', encoding='utf-8') as stream:
        stream.write(text)
    return text


def cmd_set(args):
    manifest = json.loads(open(args.manifest, encoding='utf-8').read())
    data = open(args.local_file, 'rb').read()
    hits = [e for e in manifest['files'] if e['path'] == args.key]
    if len(hits) != 1:
        raise SystemExit(f'ERROR: key {args.key!r} matches {len(hits)} entries')
    entry = hits[0]
    old = (entry['bytes'], entry['sha256'])
    entry['bytes'] = len(data)
    entry['sha256'] = hashlib.sha256(data).hexdigest()
    dump(manifest, args.manifest)
    if entry['bytes'] != old[0]:
        print(f'updated {args.key}: bytes {old[0]} -> {entry["bytes"]}')
    print(f'  sha256 {old[1][:16]} -> {entry["sha256"][:16]}')


def cmd_check(args):
    manifest = json.loads(open(args.manifest, encoding='utf-8').read())
    bad = []
    for entry in manifest['files']:
        path = f'{args.tree.rstrip("/")}/{entry["path"]}'
        try:
            data = open(path, 'rb').read()
        except OSError:
            bad.append(f'MISSING  {entry["path"]}')
            continue
        if len(data) != entry['bytes'] or hashlib.sha256(data).hexdigest() != entry['sha256']:
            bad.append(f'DRIFT    {entry["path"]}')
    if bad:
        print('\n'.join(bad))
        print(f'{len(bad)} drifted / {len(manifest["files"])} managed files')
        return 1
    print(f'OK: {len(manifest["files"])} managed files match the manifest')
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    sub = ap.add_subparsers(dest='cmd', required=True)
    s = sub.add_parser('set', help='update one entry from a local file')
    s.add_argument('--manifest', required=True)
    s.add_argument('--key', required=True, help='tree-relative path in the manifest')
    s.add_argument('--local-file', required=True)
    s.set_defaults(fn=cmd_set)
    c = sub.add_parser('check', help='verify tree against manifest')
    c.add_argument('--manifest', required=True)
    c.add_argument('--tree', required=True)
    c.set_defaults(fn=cmd_check)
    args = ap.parse_args()
    sys.exit(args.fn(args))


if __name__ == '__main__':
    main()
