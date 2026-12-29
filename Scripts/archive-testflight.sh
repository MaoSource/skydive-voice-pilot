#!/usr/bin/env bash
# Archive a Release build and export an IPA signed for App Store Connect. Uploads nothing.
# --update-signing lets Xcode create the distribution certificate and profiles it needs.
set -euo pipefail
cd "$(dirname "$0")/.."
signing=()
case "${1:-}" in
  '') ;;
  --update-signing) signing=(-allowProvisioningUpdates) ;;
  *) echo "Usage: $0 [--update-signing]" >&2; exit 2 ;;
esac
[[ -d .build/devicehub/Rust/Artifacts/DeviceHubFFI.xcframework ]] || { echo 'Run Scripts/build-macos.sh first.' >&2; exit 1; }
out=.build/testflight
archive=$out/Skydive.xcarchive
rm -rf "$out"
mkdir -p "$out"
xcodegen generate --spec project.yml
xcodebuild -project CellUseDemo.xcodeproj -scheme CellUseDemo -skipMacroValidation \
  -configuration Release -destination 'generic/platform=iOS' -derivedDataPath .build/DerivedData \
  -archivePath "$archive" ${signing[@]+"${signing[@]}"} archive
# The upload uses the same archive, so clean it before the export.
python3 Scripts/local_paths.py "$archive"
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/export" \
  -exportOptionsPlist Config/TestFlight.plist ${signing[@]+"${signing[@]}"}
python3 Scripts/verify-testflight.py "$out/export/CellUseDemo.ipa"
