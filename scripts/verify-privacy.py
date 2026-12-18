#!/usr/bin/env python3
"""Check the signed local bundle against the reviewed permission and API inventory."""
import plistlib
from pathlib import Path
import subprocess
import sys

app = Path(sys.argv[1])
root = Path(__file__).resolve().parents[1]
helper = app / 'Contents/Helpers/ASCEND Notifications.app'


def require(valid, message):
    if not valid:
        raise SystemExit(message)


for bundle, source in [(app, 'PrivacyInfo.xcprivacy'), (helper, 'NotificationSender.xcprivacy')]:
    path = bundle / 'Contents/Resources/PrivacyInfo.xcprivacy'
    require(path.read_bytes() == (root / 'assets' / source).read_bytes(), 'Manifest drift')
    manifest = plistlib.loads(path.read_bytes())
    require(manifest['NSPrivacyTracking'] is False and not manifest['NSPrivacyTrackingDomains'], 'Tracking changed')
    for api in manifest['NSPrivacyAccessedAPITypes']:
        require(api['NSPrivacyAccessedAPITypeReasons'], 'Missing reason')
    print(bundle.name, len(manifest['NSPrivacyAccessedAPITypes']), 'API categories')

plist = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
require('NSSupportsLiveActivities' not in plist and not (app / 'Contents/PlugIns/ASCENDLiveActivity.appex').exists(),
        'Obsolete Live Activity extension or metadata remains')
expected = {'NSCameraUsageDescription', 'NSMicrophoneUsageDescription',
            'NSSpeechRecognitionUsageDescription', 'NSAppleEventsUsageDescription'}
require(expected == {k for k in plist if k.endswith('UsageDescription') and plist[k]}, 'Permission inventory changed')
signed = subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', app], stderr=subprocess.DEVNULL)
declared = plistlib.loads((root / 'assets/ASCEND.entitlements').read_bytes())
if signed:
    require(plistlib.loads(signed) == declared, 'Unexpected signed entitlements')
else:
    details = subprocess.run(['codesign', '-dv', app], check=True, capture_output=True).stderr
    require(b'Signature=adhoc' in details, 'Missing signed entitlements')
    print('Ad-hoc test build without hardened runtime entitlements')
for binary in [app / 'Contents/MacOS' / name for name in ['ASCEND', 'ascend-engine', 'whisper-cli']] + [
        helper / 'Contents/MacOS/ASCEND-Notifications']:
    dependencies = subprocess.check_output(['otool', '-L', binary], text=True).splitlines()[1:]
    require(all(line.strip().startswith(('/System/Library/', '/usr/lib/')) for line in dependencies),
            f'Review non-system dependency in {binary.name}')
    print(binary.name, len(dependencies), 'system libraries')
