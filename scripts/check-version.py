#!/usr/bin/env python3
"""Validate distinct product/engine/protocol identities without changing sources."""
import json
import plistlib
from pathlib import Path
root = Path(__file__).resolve().parents[1]
version = json.loads((root / 'assets/Version.json').read_text())
plist = plistlib.loads((root / 'assets/Info.plist').read_bytes())
def require(condition, message):
    if not condition: raise SystemExit(message)
require(plist['CFBundleShortVersionString'] == version['bundle_version'], 'Bundle version mismatch')
require(plist['CFBundleVersion'] == version['build'], 'Build number mismatch')
require(plist['ASCENDProductVersion'] == version['product_version'], 'Product version mismatch')
require(version['product_version'].split('-')[0] == version['bundle_version'], 'Release base version mismatch')
require(version['protocol_version'] == 1, 'IPC version mismatch')
require(plist['LSMinimumSystemVersion'] == '13.0', 'Minimum OS changed')
print('Product, build and IPC identities verified; engine version is independently maintained.')
