#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
stage=$(mktemp -d "${TMPDIR:-/tmp}/notchplayer-spectrum.XXXXXX")
trap 'rm -rf "$stage"' EXIT
for check in SpectrumSourceCheck SpectrumCheck; do
  xcrun swiftc -swift-version 5 -parse-as-library \
    Sources/SpectrumSource.swift Sources/AudioSpectrum.swift Sources/ArtworkPalette.swift \
    Sources/SpectrumBarDisplay.swift "Tests/$check.swift" -o "$stage/$check"
  "$stage/$check"
done
