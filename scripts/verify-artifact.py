#!/usr/bin/env python3
import hashlib
import json
import os
import plistlib
import re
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
    require(manifest.get(key) == value, "Manifest mismatch: " + key)
require(engine.get('protocol_version') == 2, 'Unsupported engine protocol')
require(bool(engine.get('engine_version')), 'Missing engine version')
require(bool(re.fullmatch(r'[0-9a-f]{40,64}', manifest.get('engine_source_commit', ''))), 'Missing engine source commit')
require(plist['CFBundleVersion'] == manifest['build'], 'Build mismatch')
require(plist['CFBundleShortVersionString'] == manifest['bundle_version'], 'Bundle version mismatch')
require(plist['ASCENDProductVersion'] == manifest['product_version'], 'Product version mismatch')
helper = plistlib.loads((app/'Contents/Helpers/ASCEND Notifications.app/Contents/Info.plist').read_bytes())
require(helper['CFBundleVersion'] == manifest['build'], 'Helper build mismatch')
require(helper['CFBundleShortVersionString'] == manifest['bundle_version'], 'Helper version mismatch')
resources = app / 'Contents/Resources'
for name, key in [('PrivacyInfo.xcprivacy', 'privacy_sha256'), ('ThirdPartyLicenses/sbom.cdx.json', 'sbom_sha256')]:
    if key in manifest or os.environ.get('ASCEND_RELEASE_MODE') in ('beta', 'stable'):
        require(manifest.get(key) == hashlib.sha256((resources / name).read_bytes()).hexdigest(), 'Resource mismatch: ' + name)
if os.environ.get('GITHUB_SHA'):
    require(manifest['source_commit'] == os.environ['GITHUB_SHA'], 'Source commit mismatch')
if os.environ.get('GITHUB_SHA') or os.environ.get('ASCEND_RELEASE_MODE') in ('stable', 'beta'):
    require(manifest.get('source_dirty') is False, 'Artifact was built from uncommitted sources')
    require(manifest.get('engine_source_dirty') is False, 'Artifact was built from uncommitted engine sources')
if os.environ.get('ASCEND_RELEASE_MODE') in ('stable', 'beta'):
    pin = Path(__file__).resolve().parents[1] / 'assets/EngineRevision'
    require(pin.is_file() and pin.read_text().strip() == manifest['engine_source_commit'], 'Engine revision mismatch')
    root = Path(__file__).resolve().parents[1]
    require(subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip() == manifest['source_commit'], 'Source commit mismatch')
    require(not subprocess.check_output(['git', 'status', '--porcelain'], cwd=root, text=True).strip(), 'Client checkout is dirty')
print('Packaged product, helper, engine, protocol and manifest identities verified.')
