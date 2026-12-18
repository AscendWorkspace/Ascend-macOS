#!/usr/bin/env python3
"""Check the signed local bundle against the reviewed permission and API inventory."""
import plistlib
from pathlib import Path
import subprocess
import sys

app = Path(sys.argv[1])
root = Path(__file__).resolve().parents[1]
helper = app / 'Contents/Helpers/ASCEND Notifications.app'
widget = app / 'Contents/PlugIns/ASCENDLiveActivity.appex'


def require(valid, message):
    if not valid:
        raise SystemExit(message)


plist = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
require(bool(plist.get('NSSupportsLiveActivities')) == widget.is_dir(), 'Live Activity bundle mismatch')
bundles = [(app, 'PrivacyInfo.xcprivacy'), (helper, 'NotificationSender.xcprivacy')]
if widget.is_dir():
    bundles.append((widget, 'LiveActivity.xcprivacy'))
    widget_info = plistlib.loads((widget / 'Contents/Info.plist').read_bytes())
    require(widget_info['CFBundleIdentifier'] == plist['CFBundleIdentifier'] + '.liveactivity', 'Widget identity mismatch')
    require(widget_info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension', 'Wrong extension point')
    for key in ('CFBundleVersion', 'CFBundleShortVersionString'):
        require(widget_info[key] == plist[key], 'Widget version mismatch')
    signed_widget = subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', widget], stderr=subprocess.DEVNULL)
    require(bool(signed_widget) and plistlib.loads(signed_widget) == plistlib.loads((root / 'assets/LiveActivity.entitlements').read_bytes()), 'Unexpected widget entitlements')
for bundle, source in bundles:
    path = bundle / 'Contents/Resources/PrivacyInfo.xcprivacy'
    require(path.read_bytes() == (root / 'assets' / source).read_bytes(), 'Manifest drift')
    manifest = plistlib.loads(path.read_bytes())
    require(manifest['NSPrivacyTracking'] is False and not manifest['NSPrivacyTrackingDomains'], 'Tracking changed')
    for api in manifest['NSPrivacyAccessedAPITypes']:
        require(api['NSPrivacyAccessedAPITypeReasons'], 'Missing reason')
    print(bundle.name, len(manifest['NSPrivacyAccessedAPITypes']), 'API categories')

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
binaries = [app / 'Contents/MacOS' / name for name in ['ASCEND', 'ascend-engine', 'whisper-cli']] + [
        helper / 'Contents/MacOS/ASCEND-Notifications']
if widget.is_dir():
    binaries.append(widget / 'Contents/MacOS/ASCENDLiveActivity')
for binary in binaries:
    dependencies = subprocess.check_output(['otool', '-L', binary], text=True).splitlines()[1:]
    require(all(line.strip().startswith(('/System/Library/', '/usr/lib/')) for line in dependencies),
            f'Review non-system dependency in {binary.name}')
    print(binary.name, len(dependencies), 'system libraries')
