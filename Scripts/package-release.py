#!/usr/bin/env python3
"""Build the generic IPA for GitHub Releases: no developer account, ready to be re-signed.

Paths of this Mac that the compilers left in the binaries are overwritten with neutral
text of the same length, so the code itself doesn't change. Uploads nothing.
"""
import argparse
import hashlib
from pathlib import Path
import plistlib
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
rights = root / 'Templates/EmbeddedTunnel'
bundle_id = 'com.example.skydive'


def scrub(app):
    """Longest path first, so that the project's folder names go too."""
    paths = [str(root).encode(), str(Path.home()).encode()]
    count = 0
    for file in sorted(app.rglob('*')):
        if file.is_symlink() or not file.is_file():
            continue
        data = clean = file.read_bytes()
        for path, name in zip(paths, [b'/src', b'/home']):
            count += clean.count(path)
            clean = clean.replace(path, name[:len(path)].ljust(len(path), b'_'))
        if clean != data:
            # Changing the length would break a binary.
            assert len(clean) == len(data)
            file.write_bytes(clean)
    return count


def sign(path, entitlements=None):
    # Ad hoc. Re-signing tools read the entitlements the app needs from here.
    extra = ['--entitlements', entitlements] if entitlements else []
    subprocess.run(['codesign', '-f', '-s', '-', *extra, path], check=True, capture_output=True)


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--archive', type=Path, help='use this generic .xcarchive instead of building one')
args = parser.parse_args()
out = root / '.build/release'
archive = args.archive
if archive is None:
    archive = out / 'Skydive.xcarchive'
    shutil.rmtree(archive, ignore_errors=True)
    subprocess.run([
        'xcodebuild', '-quiet', '-project', 'CellUseDemo.xcodeproj', '-scheme', 'CellUseDemo', '-skipMacroValidation',
        '-configuration', 'Release', '-destination', 'generic/platform=iOS', '-derivedDataPath', '.build/DerivedData',
        '-archivePath', archive, f'PROBE_BUNDLE_ID={bundle_id}', 'PROBE_TEAM=',
        f'PROBE_ENTITLEMENTS={rights / "Host.entitlements"}', 'CODE_SIGNING_ALLOWED=NO', 'archive'], cwd=root, check=True)

app = out / 'Payload/CellUseDemo.app'
shutil.rmtree(app.parent, ignore_errors=True)
shutil.copytree(archive / 'Products/Applications/CellUseDemo.app', app, symlinks=True)
info = plistlib.loads((app / 'Info.plist').read_bytes())
if info['CFBundleIdentifier'] != bundle_id or list(app.rglob('embedded.mobileprovision')) or list(app.rglob('*.debug.dylib')):
    raise SystemExit('Not a generic Release build')
count = scrub(app)
for framework in sorted((app / 'Frameworks').glob('*.framework')):
    sign(framework)
sign(app / 'PlugIns/GlideTunnel.appex', rights / 'Tunnel.entitlements')
sign(app / 'PlugIns/SkydiveActivity.appex')
sign(app, rights / 'Host.entitlements')
subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
home = str(Path.home()).encode()
if any(home in f.read_bytes() for f in app.rglob('*') if f.is_file()):
    raise SystemExit('A local path is still in the app')

ipa = out / f"Skydive-Voice-Pilot-{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}-unsigned.ipa"
ipa.unlink(missing_ok=True)
subprocess.run(['zip', '-qryX', ipa, 'Payload'], cwd=out, check=True)
print(f'Overwrote {count} local paths')
print(ipa.relative_to(root))
print('SHA-256:', hashlib.sha256(ipa.read_bytes()).hexdigest())
