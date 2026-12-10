#!/usr/bin/env python3
import json
import os
import plistlib
from pathlib import Path
import subprocess
import sys
app = Path(sys.argv[1])
manifest = json.loads((app/'Contents/Resources/BuildManifest.json').read_text())
engine = json.loads(subprocess.check_output([app/'Contents/MacOS/ascend-engine', '--version']))
plist = plistlib.loads((app/'Contents/Info.plist').read_bytes())
def require(condition, message):
    if not condition: raise SystemExit(message)
for key, value in engine.items():
    require(manifest[key] == value, "Manifest mismatch: " + key)
require(plist['CFBundleVersion'] == engine['build'], 'Build mismatch')
require(plist['CFBundleShortVersionString'] == engine['bundle_version'], 'Bundle version mismatch')
require(plist['ASCENDProductVersion'] == engine['product_version'], 'Product version mismatch')
helper = plistlib.loads((app/'Contents/Helpers/ASCEND Notifications.app/Contents/Info.plist').read_bytes())
require(helper['CFBundleVersion'] == engine['build'], 'Helper build mismatch')
require(helper['CFBundleShortVersionString'] == engine['bundle_version'], 'Helper version mismatch')
if os.environ.get('GITHUB_SHA'):
    require(manifest['source_commit'] == os.environ['GITHUB_SHA'], 'Source commit mismatch')
    require(manifest.get('source_dirty') is False, 'Artifact was built from uncommitted sources')
print('Packaged product, helper, engine, protocol and manifest identities verified.')
