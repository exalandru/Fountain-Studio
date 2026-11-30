#!/bin/bash
#
# Packages the built app into a dressed disk image: dist-dmg/Fountain-Studio-<version>.dmg.
# Usage: scripts/make-dmg.sh   (env: APP=<built .app>, OUT=<output dir>; `make dmg` sets both)
#
# The image is ad-hoc signed like the app inside it: it is not notarized, and the README says so.
#
# Three stages, forced by macOS: Finder's window settings live in a .DS_Store that only Finder can write, on a mounted
# WRITABLE volume. So: create UDRW, mount, drive Finder, detach, convert to UDZO (see the macos-app-packaging skill).
#
# Three stages, forced by macOS: Finder's window settings (background picture,
# icon size and coordinates, window frame) live in a `.DS_Store` that only Finder
# can write, and only on a mounted, WRITABLE volume. A compressed image is
# read-only. So: create UDRW, mount, drive Finder, detach, convert to UDZO.
set -euo pipefail

# ── CONFIG ────────────────────────────────────────────────────────────────
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${APP:-$ROOT/dist/Fountain Studio.app}"
OUT="${OUT:-$ROOT/dist-dmg}"
ART="$ROOT/assets/dmg"          # background.png + background@2x.png, committed (make dmg-background)
ICNS="$ROOT/assets/AppIcon.icns"  # the volume icon, the app's own

ART_W=700                        # must match the background artwork
ART_H=400
TITLEBAR=28                      # measured on macOS 26
WINDOW_LEFT=200
WINDOW_TOP=140
ICON_SIZE=92
APP_POS="190, 185"               # icon CENTRES; must agree with scripts/dmg-background.py
APPLICATIONS_POS="510, 185"
# ──────────────────────────────────────────────────────────────────────────

[ -d "$APP" ] || { echo "$APP is missing. Build it first."; exit 1; }

# Read the version from the BUILT bundle, not from source: only the bundle is a
# statement about the thing actually being packaged. Reading source again lets a
# stale build ship under a fresh version number.
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
  "$APP/Contents/Info.plist" 2>/dev/null || true)"
[ -n "$VERSION" ] || { echo "could not read CFBundleShortVersionString"; exit 1; }

APP_NAME="$(basename "$APP")"
mkdir -p "$OUT"
DMG="$OUT/Fountain-Studio-$VERSION.dmg"
VOLUME="Fountain Studio $VERSION"
STAGE="$(mktemp -d)"
RW="$(mktemp -u)/rw.dmg"
mkdir -p "$(dirname "$RW")"

MOUNTPOINT=""
cleanup() {
  # Detach before deleting: a mounted image cannot be removed and the loop
  # device would leak for the rest of the session.
  if [ -n "$MOUNTPOINT" ] && [ -d "$MOUNTPOINT" ]; then
    hdiutil detach "$MOUNTPOINT" -force -quiet 2>/dev/null || true
  fi
  rm -rf "$STAGE" "$(dirname "$RW")"
}
trap cleanup EXIT

echo "==> packaging $VOLUME"
# `cp -R`, not a move: the built app stays where the build put it, so packaging
# twice does not consume the thing it packages.
cp -R "$APP" "$STAGE/$APP_NAME"
ln -s /Applications "$STAGE/Applications"

# HiDPI background: ONE TIFF carrying both resolutions. Finder picks the @2x
# representation on Retina; a lone 1x PNG is upscaled and looks soft on every
# modern Mac. Absent artwork is a warning, not a failure — the image still
# installs, it just opens with Finder's defaults.
DRESSED=0
if [ -f "$ART/background.png" ] && [ -f "$ART/background@2x.png" ]; then
  mkdir -p "$STAGE/.background"
  if tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" \
      -out "$STAGE/.background/background.tiff" >/dev/null 2>&1; then
    DRESSED=1
  else
    echo "warning: could not build the HiDPI background; falling back to 1x"
    cp "$ART/background.png" "$STAGE/.background/background.png"
    DRESSED=2
  fi
else
  echo "warning: $ART/background*.png missing"
fi

rm -f "$DMG"

# ── Stage one: a writable image ───────────────────────────────────────────
hdiutil create -volname "$VOLUME" -srcfolder "$STAGE" -format UDRW -fs HFS+ -quiet "$RW"

MOUNTPOINT="/Volumes/$VOLUME"

# A volume of this name left over from an interrupted build has to go FIRST.
# macOS does not refuse a duplicate name, it RENAMES the new mount to
# "Fountain Studio 1.2.3 1" — so `tell disk "Fountain Studio 1.2.3"` would find the stale one and
# dress it, and this build would ship undressed with no error anywhere.
if [ -d "$MOUNTPOINT" ]; then
  echo "    detaching a leftover $VOLUME"
  hdiutil detach "$MOUNTPOINT" -force -quiet 2>/dev/null || {
    echo "$MOUNTPOINT is mounted and could not be detached; unmount it and retry."
    exit 1
  }
fi

# Mounted at its natural place under /Volumes, deliberately — NOT via
# `-mountpoint <tmpdir>`. Finder resolves `disk "<name>"` only for volumes
# mounted under /Volumes; with a custom mountpoint every `tell disk` below fails
# with -1728 and the window is never dressed. `-nobrowse` still keeps it out of
# the user's sidebar; it does not hide the volume from Apple Events.
hdiutil attach "$RW" -nobrowse -noautoopen -quiet
[ -d "$MOUNTPOINT" ] || { echo "the image did not mount at $MOUNTPOINT"; exit 1; }

# Hide the machinery BEFORE Finder looks at the volume. Ordering is load-bearing:
# run after the AppleScript and the `.background` folder has already been
# catalogued into the .DS_Store as a visible item, so it shows up in the shipped
# window, captioned ".background".
chflags hidden "$MOUNTPOINT/.background" 2>/dev/null || true

# ── Stage two: Finder arranges the window and writes .DS_Store ────────────
#
# * The app on the LEFT, Applications on the RIGHT. The default layout has them
#   reversed, so the drag runs right-to-left — backwards from every installer
#   people know. This is the fix that matters most and it costs nothing.
# * `bounds` is the window FRAME; the background fills the CONTENT area, which is
#   shorter by the title bar. Get this wrong and Finder tiles the picture,
#   leaving a bare strip on the right.
# * `arrangement not arranged` and no `sort` key: snap-to-grid would silently
#   move the icons off the picture.
if [ "$DRESSED" != "0" ]; then
  BACKGROUND_FILE="background.tiff"
  [ "$DRESSED" = "2" ] && BACKGROUND_FILE="background.png"

  # `|| echo`: a host where Finder is unavailable or refuses automation (no Apple
  # Events permission, headless CI) must still produce an installable image.
  osascript <<APPLESCRIPT >/dev/null 2>&1 || echo "warning: Finder would not dress the window; the image is plain but valid"
    tell application "Finder"
      tell disk "$VOLUME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set sidebar width of container window to 0
        set the bounds of container window to {$WINDOW_LEFT, $WINDOW_TOP, $((WINDOW_LEFT + ART_W)), $((WINDOW_TOP + ART_H + TITLEBAR))}
        set options to the icon view options of container window
        set arrangement of options to not arranged
        set icon size of options to $ICON_SIZE
        set text size of options to 12
        set background picture of options to file ".background:$BACKGROUND_FILE"
        set position of item "$APP_NAME" of container window to {$APP_POS}
        set position of item "Applications" of container window to {$APPLICATIONS_POS}
        -- Force the write, then let the daemon flush it. Without the delay the
        -- .DS_Store is sometimes still buffered at detach and the whole
        -- arrangement is lost.
        close
        open
        update without registering applications
        delay 2
        close
      end tell
    end tell
APPLESCRIPT
fi

# The volume's own icon, AFTER the Finder pass: Finder rewrites the volume's metadata when its window closes, and an
# icon (and custom-icon flag) written before that is gone from the shipped image.
if [ -f "$ICNS" ]; then
  cp "$ICNS" "$MOUNTPOINT/.VolumeIcon.icns"
  chflags hidden "$MOUNTPOINT/.VolumeIcon.icns" 2>/dev/null || true
  SetFile -a C "$MOUNTPOINT" 2>/dev/null || echo "warning: could not set the custom-icon flag"
fi

sync
hdiutil detach "$MOUNTPOINT" -quiet
MOUNTPOINT=""

# ── Stage three: the compressed image that ships ──────────────────────────
# The conversion preserves the .DS_Store.
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -quiet -o "$DMG"

# Ad-hoc, as the app inside it is. Not a notarized release; say so in the README
# rather than implying otherwise.
codesign --force --sign - "$DMG" >/dev/null 2>&1 || \
  echo "warning: ad-hoc signing the image failed; it still mounts"

echo "==> $DMG"
du -sh "$DMG" | awk '{print "    " $1}'
