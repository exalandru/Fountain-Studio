# Fountain Studio -- entry point. Run from the repository root.
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
DIST := $(ROOT)/dist
APP  := $(DIST)/Fountain Studio.app
DMG_DIR := $(ROOT)/dist-dmg
# CFBundleVersion: one integer, the repository's commit count (monotonic on main). Override with BUILD=<n>.
BUILD ?= $(shell git -C "$(ROOT)" rev-list --count HEAD)

.PHONY: help app dmg release dmg-background test install run clean editor-demo editor-bench

help:
	@printf '%s\n' \
		'make app      Build dist/Fountain Studio.app (release binary; ad-hoc signed unless QUANTUM_SIGN_IDENTITY is set)' \
		'make dmg      Build the app, then package it: dist-dmg/Fountain-Studio-<version>.dmg' \
		'make release QUANTUM_SIGN_IDENTITY="Developer ID Application: NAME (TEAMID)"  Committed tree only: sign, notarize and staple the app and the image' \
		'make dmg-background  Redraw assets/dmg/background*.png (Pillow via uv; the PNGs are committed)' \
		'make test     Run the Swift test suites' \
		'make install  Copy the app to /Applications (replaces the installed app!)' \
		'make run      Build and open the app' \
		'make editor-demo [FILE=path] [STATE=k=v,k=v]  Open the Step 3 editor test window (default: Tests/Fixtures/complet.fountain; never writes FILE)' \
		'make editor-bench [FILE=path]  Release timings of the editor on a file (I5)' \
		'make clean    Remove dist/ and the SwiftPM build directory'

app:
	cd "$(ROOT)" && swift build -c release
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cd "$(ROOT)" && BIN=$$(swift build -c release --show-bin-path); \
	  cp "$$BIN/FountainStudioApp" "$(APP)/Contents/MacOS/FountainStudio"; \
	  for b in FountainStudio_FountainStudio FountainStudio_FountainAppModel; do cp -R "$$BIN/$$b.bundle" "$(APP)/Contents/Resources/"; done
	test -n "$(BUILD)" || { echo "BUILD is empty (git rev-list --count HEAD failed)" >&2; exit 1; }
	sed -e 's/__BUILD__/$(BUILD)/g' "$(ROOT)/Info.plist" > "$(APP)/Contents/Info.plist"
	cp "$(ROOT)/assets/AppIcon.icns" "$(APP)/Contents/Resources/AppIcon.icns"
	"$(ROOT)/scripts/sign.sh" app "$(APP)"
	@echo "built $(APP) (build $(BUILD))"

# The disk image is built from $(APP): pass DIST=<dir> to keep a running dist/ app untouched.
dmg: app
	cd "$(ROOT)" && APP="$(APP)" OUT="$(DMG_DIR)" scripts/make-dmg.sh

# The only way to build what gets published: a committed tree and a Developer ID identity (scripts/release-guard.sh).
# The app and the image are signed with it, notarized and stapled (scripts/sign.sh, keychain profile "quantum-notary").
release:
	@cd "$(ROOT)" && scripts/release-guard.sh
	QUANTUM_NOTARIZE=1 $(MAKE) -C "$(ROOT)" dmg

dmg-background:
	cd "$(ROOT)" && env -u PYTHONPATH -u VIRTUAL_ENV uv run --no-project --with pillow python scripts/dmg-background.py assets/dmg

# Guarded: a timeout or a runaway allocation kills swift test AND its test helpers.
test:
	cd "$(ROOT)" && scripts/swift-test-guarded.sh

install: app
	rm -rf "/Applications/Fountain Studio.app"
	cp -R "$(APP)" "/Applications/Fountain Studio.app"
	@echo "installed /Applications/Fountain Studio.app"

run: app
	open "$(APP)"

FILE ?= $(ROOT)/Tests/Fixtures/complet.fountain
STATE ?=

editor-demo:
	cd "$(ROOT)" && swift build -c release
	cd "$(ROOT)" && exec "$$(swift build -c release --show-bin-path)/FountainStudioApp" --editor-demo "$(FILE)" $(if $(STATE),--demo-state "$(STATE)")

editor-bench:
	cd "$(ROOT)" && swift build -c release
	cd "$(ROOT)" && "$$(swift build -c release --show-bin-path)/FountainStudioApp" --editor-bench "$(FILE)"

clean:
	rm -rf "$(DIST)" "$(ROOT)/.build"
