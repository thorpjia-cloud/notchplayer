#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
stage=$(mktemp -d "${TMPDIR:-/tmp}/notchplayer-diagnosis.XXXXXX")
trap 'rm -rf "$stage"' EXIT
fixture="$stage/Fixture.app/Contents"
export NOTCH_DIAGNOSIS_FIXTURE="$stage"
mkdir -p "$fixture/MacOS" "$fixture/Resources"
cat > "$fixture/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>test.notchplayer.offline-diagnosis</string>
<key>CFBundleExecutable</key><string>check</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
# Compile the real panel model without running the app delegate or window server entry point.
awk '/^struct StableBackdrop:/{exit} {print}' Sources/NotchPlayer.swift > "$stage/NookModel.swift"
# Keep the production journal implementation pointed at the isolated fixture directory.
sed 's@FileManager.default.homeDirectoryForCurrentUser@URL(fileURLWithPath: ProcessInfo.processInfo.environment["NOTCH_DIAGNOSIS_FIXTURE"]!)@' Sources/ArtworkJournal.swift > "$stage/ArtworkJournal.swift"
# Route only the executable boundary through the fixture. The production retry
# path handles a missing executable before the fixture installs its Perl link.
sed 's@URL(fileURLWithPath: "/usr/bin/perl")@URL(fileURLWithPath: ProcessInfo.processInfo.environment["NOTCH_DIAGNOSIS_FIXTURE"]! + "/fixture-perl")@' Sources/MediaService.swift > "$stage/MediaService.swift"
[[ "$(grep -c 'NOTCH_DIAGNOSIS_FIXTURE' "$stage/ArtworkJournal.swift")" == 1 ]]
[[ "$(grep -c 'NOTCH_DIAGNOSIS_FIXTURE' "$stage/MediaService.swift")" == 1 ]]
cat > "$fixture/Resources/mediaremote-adapter.pl" <<'PERL'
use strict;
use warnings;
$| = 1;
my $marker = "$ENV{NOTCH_DIAGNOSIS_FIXTURE}/listener-started";
if (!-f $marker) {
    open my $file, ">", $marker or die $!;
    close $file;
    print "broken JSON\n{\"unexpected\":{}}\n{\"payload\":{\"playing\":false}}\n";
    select(undef, undef, undef, 0.10);
    exit 78;
}
print "{\"payload\":{\"title\":\"Fixture ";
select(undef, undef, undef, 0.10);
print "recovered\",\"bundleIdentifier\":\"test.notchplayer.fixture-player\",\"playing\":false}}\n";
sleep 5;
PERL
swift=(xcrun swiftc -swift-version 5 -parse-as-library)
"${swift[@]}" Sources/PlaybackSession.swift Tests/PlaybackSessionCheck.swift -o "$stage/session"
"${swift[@]}" Sources/PlaybackProgress.swift Tests/PlaybackProgressCheck.swift -o "$stage/progress"
"${swift[@]}" "$stage/NookModel.swift" "$stage/ArtworkJournal.swift" \
  Sources/ArtworkState.swift "$stage/MediaService.swift" Sources/ArtworkPalette.swift \
  Sources/HighResolutionArtwork.swift Sources/CompactLyrics.swift Sources/CatalogLyrics.swift \
  Sources/LyricWordTiming.swift Sources/PlaybackSession.swift Sources/PlaybackProgress.swift Sources/LyricHealthMonitor.swift \
  Sources/PanelSwipe.swift Sources/NotchLayout.swift Sources/GlassMotion.swift Sources/SpectrumSource.swift \
  Tests/LyricDiagnosisCheck.swift -o "$fixture/MacOS/check"
"$stage/session"
"$stage/progress"
"$fixture/MacOS/check" "$@"
