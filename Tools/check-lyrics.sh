#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
stage=$(mktemp -d "${TMPDIR:-/tmp}/notchplayer-lyrics-check.XXXXXX")
trap 'rm -rf "$stage"' EXIT
sources=(
  Sources/ArtworkState.swift Sources/ArtworkJournal.swift Sources/HighResolutionArtwork.swift
  Sources/CatalogLyrics.swift Sources/CompactLyrics.swift Sources/LyricWordTiming.swift
  Sources/PlaybackProgress.swift Sources/LyricHealthMonitor.swift
)
for check in LyricPipelineCheck LyricHealthCheck; do
  xcrun swiftc -swift-version 5 -parse-as-library "${sources[@]}" "Tests/$check.swift" -o "$stage/$check"
  "$stage/$check"
done
