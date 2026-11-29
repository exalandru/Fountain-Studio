# Fountain Studio (native) -- entry point. Run from native/.
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
DIST := $(ROOT)/dist
APP  := $(DIST)/Fountain Studio.app

.PHONY: help app dmg test install run clean editor-demo editor-bench

help:
	@printf '%s\n' \
		'make app      Build dist/Fountain Studio.app (release binary, ad-hoc signed)' \
		'make dmg      Package the app into a disk image (TODO, not implemented)' \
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
	cp "$(ROOT)/Info.plist" "$(APP)/Contents/Info.plist"
	cp "$(ROOT)/assets/AppIcon.icns" "$(APP)/Contents/Resources/AppIcon.icns"
	codesign --force --deep -s - "$(APP)"
	@echo "built $(APP)"

dmg:
	@echo "make dmg: TODO -- packaging arrives with step 10" >&2; exit 1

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
