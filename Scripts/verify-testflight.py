#!/usr/bin/env python3
"""Check an exported IPA (or an archived .app) before it is uploaded to App Store Connect."""
from pathlib import Path
import json
import plistlib
import subprocess
import sys
import tempfile

from local_paths import remain

TUNNEL = 'com.apple.developer.networking.networkextension'
CARPLAY = 'com.apple.developer.carplay-voice-based-conversation'
root = Path(__file__).resolve().parents[1]
problems = []


def check(condition, message):
    if not condition:
        problems.append(message)


def entitlements(bundle):
    data = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', bundle],
                          check=True, capture_output=True).stdout
    return plistlib.loads(data) if data else {}


def verify(app):
    subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    version = info['CFBundleShortVersionString'], info['CFBundleVersion']
    source = plistlib.loads((root / 'Config/Info.plist').read_bytes())
    check(version == (source['CFBundleShortVersionString'], source['CFBundleVersion']), 'App version differs from Config/Info.plist')
    check((app / 'PrivacyInfo.xcprivacy').is_file(), 'The app has no privacy manifest')
    # App Store Connect rejects a build without these, even for APIs only WebRTC references.
    for key in ['NSCameraUsageDescription', 'NSMicrophoneUsageDescription',
                'NSPhotoLibraryAddUsageDescription', 'NSLocalNetworkUsageDescription']:
        check(info.get(key), f'Missing {key}')
    check(not list(app.rglob('*.debug.dylib')), 'This is a debug build')
    check(not remain(app), 'A local path of this Mac is still in the app')
    # App Store Connect rejects Shortcuts actions that name Apple products (error 90626).
    metadata = list(app.rglob('extract.actionsdata'))
    check(metadata, 'No App Intents metadata found')
    for path in metadata:
        for name, action in json.loads(path.read_text())['actions'].items():
            texts = [action['title']['key'],
                     ((action.get('descriptionMetadata') or {}).get('descriptionText') or {}).get('key', '')]
            for text in texts:
                check('iphone' not in text.lower(), f'{name}: App Intent text contains "iPhone": {text}')
    extensions = sorted((app / 'PlugIns').glob('*.appex'))
    check([e.stem for e in extensions] == ['GlideTunnel', 'SkydiveActivity'], 'An extension is missing')
    for bundle in [app, *extensions]:
        about = plistlib.loads((bundle / 'Info.plist').read_bytes())
        check((about['CFBundleShortVersionString'], about['CFBundleVersion']) == version, f'{bundle.name}: version differs')
        rights = entitlements(bundle)
        check(not rights.get('get-task-allow'), f'{bundle.name}: signed for development')
        profile = plistlib.loads(subprocess.run(
            ['security', 'cms', '-D', '-i', bundle / 'embedded.mobileprovision'],
            check=True, capture_output=True).stdout)
        check('ProvisionedDevices' not in profile, f'{bundle.name}: profile is limited to registered devices')
        if bundle.stem != 'SkydiveActivity':
            check('packet-tunnel-provider' in rights.get(TUNNEL, []), f'{bundle.name}: no packet tunnel entitlement')
        if bundle == app:
            print('CarPlay entitlement:', 'yes' if rights.get(CARPLAY) else 'no')
    print('Version {} ({})'.format(*version))


path = Path(sys.argv[1])
if path.suffix == '.app':
    verify(path)
else:
    with tempfile.TemporaryDirectory() as folder:
        subprocess.run(['ditto', '-x', '-k', path, folder], check=True)
        verify(next(Path(folder, 'Payload').glob('*.app')))
if problems:
    sys.exit('\n'.join(problems))
print('Ready to upload:', path)
