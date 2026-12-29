#!/usr/bin/env python3
"""Overwrite the paths of this Mac that compilers leave in an app's binaries.

The neutral text has the same length, so the code itself doesn't change. Signatures break:
sign again afterwards. As a script, it cleans an .xcarchive and signs it as it was signed.
"""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
home = str(Path.home()).encode()


def files(app):
    return [f for f in sorted(app.rglob('*')) if f.is_file() and not f.is_symlink()]


def remain(app):
    return [str(f.relative_to(app)) for f in files(app) if home in f.read_bytes()]


def scrub(app):
    """Longest path first, so that the project's folder names go too."""
    count = 0
    for file in files(app):
        data = clean = file.read_bytes()
        for path, name in [(str(root).encode(), b'/src'), (home, b'/home')]:
            count += clean.count(path)
            clean = clean.replace(path, name[:len(path)].ljust(len(path), b'_'))
        if clean != data:
            # Changing the length would break a binary.
            assert len(clean) == len(data)
            file.write_bytes(clean)
    return count


def identity(bundle):
    """The certificate's hash, because two certificates can share a name."""
    text = subprocess.run(['codesign', '-dvv', bundle], check=True, capture_output=True, text=True).stderr
    name = next(line.split('=', 1)[1] for line in text.splitlines() if line.startswith('Authority='))
    listed = subprocess.run(['security', 'find-identity', '-v', '-p', 'codesigning'],
                            check=True, capture_output=True, text=True).stdout
    return next(line.split()[1] for line in listed.splitlines() if f'"{name}"' in line)


if __name__ == '__main__':
    app = next((Path(sys.argv[1]) / 'Products/Applications').glob('*.app'))
    signer = identity(app)
    count = scrub(app)
    # Inside out: the app's signature covers the others.
    for bundle in [*sorted((app / 'Frameworks').glob('*.framework')), *sorted((app / 'PlugIns').glob('*.appex')), app]:
        subprocess.run(['codesign', '-f', '-s', signer, '--preserve-metadata=identifier,entitlements,flags',
                        '--generate-entitlement-der', bundle], check=True, capture_output=True)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
    print(f'Overwrote {count} local paths')
