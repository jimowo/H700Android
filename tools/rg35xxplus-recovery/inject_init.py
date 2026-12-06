#!/usr/bin/env python3
"""Inject the recovery entry into the stock init AFTER TF1 detection.

2026-12-01 fix for the boot-logo hang incident (see
docs/RG35XXPLUS_RECOVERY_20261129.md): the first attempt injected the
recovery block before the TF1 detection lines, so the keycheck poll
blocked the SDIO controller probe loop on some boot timings and the
device hung at the ROC logo. The block must run only after TF1 has been
detected, which this anchor enforces.

Usage: python3 inject_init.py <extracted-init-file>
Idempotent: refuses to inject twice.
"""
import sys

p = sys.argv[1]
s = open(p).read()
anchor = '    [ -n "$TF1" ] && [ -b "${TF1}p5" ] && [ -b "${TF1}p6" ] && [ -b "${TF1}p7" ] || fail "TF1 is unavailable"\n'
n = s.count(anchor)
if n != 1:
    # try without leading indentation
    anchor = anchor.lstrip()
    n = s.count(anchor)
assert n == 1, "anchor count=%d" % n
assert 'recovery/bin/keycheck' not in s, "already injected"

block = anchor + '''
# ROC OS recovery: hold L1+R1 at boot or pass "recovery" on the kernel cmdline.
# Placed AFTER TF1 detection so the key poll never delays the controller probe.
if [ -x /recovery/bin/keycheck ]; then
    if /recovery/bin/keycheck || grep -q "recovery" /proc/cmdline; then
        echo "[recovery] entering recovery mode"
        exec /bin/sh /recovery/start.sh
    fi
fi
'''
s = s.replace(anchor, block, 1)
open(p, 'w').write(s)
print("injected after TF1 detection")
