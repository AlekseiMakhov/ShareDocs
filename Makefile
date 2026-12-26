# ShareDocs build entry points. The Xcode project is generated from project.yml.

PROJECT  := ShareDocs.xcodeproj
SCHEME   := ShareDocs
PACKAGE  := Packages/ShareKit
DERIVED  := build/DerivedData
PRODUCTS := $(DERIVED)/Build/Products
APP      := ShareDocs.app
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Launch Services and pluginkit tell installed builds apart by number, so each one gets a new one.
BUILD_NUMBER := $(shell git rev-list --count HEAD 2>/dev/null || echo 1)

# Automatic signing may need to register the App ID or this Mac.
XCODEBUILD := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED) \
	-allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet

SWIFT_SOURCES := Apps $(PACKAGE)/Package.swift $(PACKAGE)/Sources $(PACKAGE)/Tests

.DEFAULT_GOAL := build
.PHONY: project build test test-bonjour run install dmg notarize release icon format lint check clean

project:
	xcodegen generate --use-cache --quiet

build: project
	$(XCODEBUILD) -destination 'platform=macOS,arch=arm64' -configuration Debug build

test:
	swift test --package-path $(PACKAGE)

# Looks into the real local network, so it is not a part of `check`.
test-bonjour:
	SHAREDOCS_BONJOUR=1 swift test --package-path $(PACKAGE) --filter BonjourTests

# The stage gate: everything builds, every test passes, the sources are formatted.
check: build test lint

run: build
	open "$(PRODUCTS)/Debug/ShareDocs Debug.app"

# Apple silicon and Intel, as the app is given to other people.
install: project
	$(XCODEBUILD) -destination 'generic/platform=macOS' -configuration Release build \
		CURRENT_PROJECT_VERSION=$(BUILD_NUMBER)
	-pkill -x ShareDocs
	rm -rf "/Applications/$(APP)"
	ditto "$(PRODUCTS)/Release/$(APP)" "/Applications/$(APP)"
	# Only the installed copy may offer its service and its Finder extension.
	-$(LSREGISTER) -u "$(PRODUCTS)/Release/$(APP)"
	$(LSREGISTER) -f "/Applications/$(APP)"
	open "/Applications/$(APP)"

# For other people: signed with Developer ID, packed into build/ShareDocs-<version>.dmg.
dmg: project
	Tools/dmg/make_dmg.sh $(BUILD_NUMBER)

# Apple checks the image, and its ticket is attached. Once before: xcrun notarytool store-credentials (see README).
notarize:
	Tools/dmg/notarize.sh

release: check dmg notarize

icon:
	python3 Tools/icon/make_icon.py

format:
	xcrun swift-format format --in-place --recursive $(SWIFT_SOURCES)

lint:
	xcrun swift-format lint --strict --recursive $(SWIFT_SOURCES)

clean:
	rm -rf build $(PACKAGE)/.build
