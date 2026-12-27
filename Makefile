# Everything goes through here so local runs and CI use the same commands.
# Until the self-signed certificate exists (`make cert`), pass SIGN_IDENTITY=- (ad-hoc).
#
# Saved sign-ins survive a rebuild only when the app is signed with an Apple team: macOS ties a keychain item to a
# self-signed or ad-hoc app's build hash, so every rebuild read as signed out. To sign with your Apple Development
# certificate, put this in local.mk (not in Git), with the OU of that certificate:
#   SIGN_IDENTITY = Apple Development
#   DEVELOPMENT_TEAM = <team ID>
#
# Trakt sign-in needs a Trakt app's client ID in local.mk too (CONTRIBUTING.md, "Trakt"):
#   TRAKT_CLIENT_ID = <client ID>
-include local.mk
SIGN_IDENTITY ?= Kinofin Self-Signed
DEVELOPMENT_TEAM ?=
TRAKT_CLIENT_ID ?=
TRAKT_REDIRECT_URI ?= kinofin://trakt
# Local builds are 1. In the release workflow: its run number plus BUILD_NUMBER_OFFSET (release.yml says why).
BUILD ?= $(if $(BUILD_NUMBER_OFFSET),$(shell echo $$(($(GITHUB_RUN_NUMBER) + $(BUILD_NUMBER_OFFSET)))),1)
# The public half of the key that signs the Mac app's updates (docs/releasing.md, "Mac updates"). Not a secret: every
# released app carries it. Only release-mac-signed uses it.
SPARKLE_PUBLIC_KEY ?=
# What every build shares: the project, where its output goes, the Trakt keys and the build number.
XCODE = xcodebuild -project Kinofin.xcodeproj -derivedDataPath build/DerivedData \
	TRAKT_CLIENT_ID="$(TRAKT_CLIENT_ID)" TRAKT_REDIRECT_URI="$(TRAKT_REDIRECT_URI)" CURRENT_PROJECT_VERSION="$(BUILD)"
MAC_XCODEBUILD = $(XCODE) -scheme Kinofin
IOS_XCODEBUILD = $(XCODE) -scheme Kinofin-iOS
# Without a team, the hardened runtime of a Release build refuses to load Sparkle: it wants both signed by the same one.
XCODEBUILD = $(MAC_XCODEBUILD) CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$(SIGN_IDENTITY)" DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" \
	$(if $(DEVELOPMENT_TEAM),,ENABLE_HARDENED_RUNTIME=NO)
RELEASE_APP = build/DerivedData/Build/Products/Release/Kinofin.app
DEBUG_APP = build/DerivedData/Build/Products/Debug/Kinofin Dev.app
# What project.yml sets for Debug, for a Release build: Kinofin Dev, which leaves the released app and its data alone.
DEV_BUILD_SETTINGS = KINOFIN_ID_SUFFIX=.debug KINOFIN_NAME="Kinofin Dev"
DEV_APP = build/DerivedData/Build/Products/Release/Kinofin Dev.app
RELEASE_IOS_APP = build/DerivedData/Build/Products/Release-iphoneos/Kinofin-iOS.app
VERSION = $(shell sed -n 's/^ *MARKETING_VERSION: *//p' project.yml)
MAC_DMG = dist/Kinofin-$(VERSION).dmg
# The disk image people download, from a folder that holds only the app: a link to Applications goes beside it.
MAKE_DMG = f() { ln -s /Applications "$$1/Applications"; hdiutil create -quiet -ov -volname Kinofin -srcfolder "$$1" "$$2"; }; f
IOS_IPA = dist/Kinofin-$(VERSION).ipa
APP_STORE_CONNECT_AUTH = -authenticationKeyPath "$(APP_STORE_CONNECT_KEY_PATH)" \
	-authenticationKeyID "$(APP_STORE_CONNECT_KEY_ID)" -authenticationKeyIssuerID "$(APP_STORE_CONNECT_ISSUER_ID)"

.PHONY: build-tv test-tv install-tv unlocked frametest dev-release appcast cert project build build-ios-sim build-ios install-phone test run release release-mac release-mac-signed release-ipa testflight build-number clean lint format worktree

project:
	xcodegen generate
	@# Xcode notes which packages it resolved here. Without the file it writes them into the package's own, which is in Git
	@# and must not hold Sparkle: every build would change it, and every `swift test` change it back.
	@set -eu; folder=Kinofin.xcodeproj/project.xcworkspace/xcshareddata/swiftpm; mkdir -p "$$folder"; \
		test -f "$$folder/Package.resolved" || cp Packages/KinofinKit/Package.resolved "$$folder/"

build: project
	$(XCODEBUILD) -configuration Debug -destination 'platform=macOS,arch=arm64' $(MAC_BUILD_SETTINGS) build
	@# An incremental build leaves the bundle's date alone, and macOS then keeps showing the icon it cached for it.
	touch "$(DEBUG_APP)"

# ARCHS in project.yml doesn't reach the package: its Intel half, never linked, took half the CPU time (2026-12-26).
build-ios-sim: project
	$(IOS_XCODEBUILD) -configuration $(IOS_CONFIG) -destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build

# IOS_CONFIG=Release is the optimised build: use it to judge speed and feel on a phone.
IOS_CONFIG ?= Debug
IOS_DEVICE_XCODEBUILD = $(IOS_XCODEBUILD) -destination 'generic/platform=iOS' \
	-allowProvisioningUpdates CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)"

# Xcode forgets its Apple account when a signed build starts on a locked Mac (developer.apple.com/forums/thread/772849).
unlocked:
	@! ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes' || { echo "Unlock this Mac first: a signed build would sign Xcode out."; exit 1; }

build-ios: unlocked project
	@test -n "$(DEVELOPMENT_TEAM)" || { echo "Set DEVELOPMENT_TEAM in local.mk before running make build-ios."; exit 1; }
	$(IOS_DEVICE_XCODEBUILD) -configuration $(IOS_CONFIG) build

# Builds, installs and opens the app on the iPhone named by PHONE in local.mk (its UDID from
# `xcrun devicectl list devices`). Works over Wi-Fi once the phone has been paired by cable once.
install-phone: build-ios
	@test -n "$(PHONE)" || { echo "Set PHONE (the iPhone's UDID) in local.mk."; exit 1; }
	xcrun devicectl device install app --device $(PHONE) build/DerivedData/Build/Products/$(IOS_CONFIG)-iphoneos/Kinofin-iOS.app
	@# Use the registered bundle ID from project.yml for the already-installed app.
	xcrun devicectl device process launch --device $(PHONE) --terminate-existing com.kinofin.Kinofin

# After an edit: does the iPhone and iPad code compile? Builds KinofinTouch and what it uses, only what changed: 5 s
# after one line, where the app takes 9 to 18 (2026-12-26). It leaves out App-iOS, App-Widgets, KinofinMPV and the
# optimiser. No colours: cut halves their links, and a terminal then hides the next error's file and line.
.PHONY: check-ios
check-ios:
	@set -o pipefail; swift build --package-path Packages/KinofinKit --swift-sdk arm64-apple-ios-simulator \
		--target KinofinTouch --no-color-diagnostics 2>&1 | grep -E '^(/.*)?error: |^Build complete' | cut -c1-300

# The Android TV app (CONTRIBUTING.md, "The TV app"). Homebrew's JDK and Android SDK, unless the environment names others.
TV_JAVA = $(or $(JAVA_HOME),$(shell brew --prefix)/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home)
TV_SDK = $(or $(ANDROID_HOME),$(shell brew --prefix)/share/android-commandlinetools)
TV_GRADLE = cd android && JAVA_HOME="$(TV_JAVA)" ANDROID_HOME="$(TV_SDK)" ./gradlew -q
TV_ADB = "$(TV_SDK)/platform-tools/adb"

build-tv:
	$(TV_GRADLE) assembleRelease
	@echo android/build/outputs/apk/release/kinofin-tv-release.apk

test-tv:
	$(TV_GRADLE) testDebugUnitTest

# Builds, installs and opens it on the TV whose IP address is TV, given here or in local.mk. The TV needs ADB debugging on,
# and asks once whether to trust this Mac.
install-tv: build-tv
	@test -n "$(TV)" || { echo "Set TV to the TV's IP address: make install-tv TV=192.168.1.20"; exit 1; }
	$(TV_ADB) connect "$(TV):5555"
	$(TV_ADB) -s "$(TV):5555" install -r android/build/outputs/apk/release/kinofin-tv-release.apk
	$(TV_ADB) -s "$(TV):5555" shell monkey -p com.kinofin.tv.dev -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null

# Fast loop: no Xcode project needed. Includes the view snapshot tests.
# Tests leave scratch folders behind (about 3 GB a day at worst, 2026-12-06): clear any over half an hour old first,
# which spares a run in progress.
test:
	-find "$${TMPDIR:-/tmp}" -maxdepth 1 \( -name 'kinofin-tests-*' -o -name 'kinofin-downloads-*' \) -mmin +30 -exec rm -rf {} +
	-find ~/Library/Preferences -maxdepth 1 -name 'kinofin-tests-*.plist' -mmin +30 -delete
	bash scripts/check-facts.sh
	swift test --package-path Packages/KinofinKit $(SWIFT_TEST_FLAGS)

release: release-mac

release-mac: project
	$(XCODEBUILD) -configuration Release -destination 'generic/platform=macOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build
	codesign --verify --deep --strict $(RELEASE_APP)
	@mkdir -p build dist
	@set -eu; staging=$$(mktemp -d "$(CURDIR)/build/dmg.XXXXXX"); trap 'rm -rf "$$staging"' EXIT; \
		mkdir "$$staging/image"; ditto "$(RELEASE_APP)" "$$staging/image/Kinofin.app"; $(MAKE_DMG) "$$staging/image" "$(MAC_DMG)"
	@ls -lh $(MAC_DMG)

# Sign the shipped copy from the inside out so bundled code gets the same runtime and timestamp as the app: a
# framework's helpers before the framework. Of Sparkle's, only Downloader.xpc keeps its entitlements, as Sparkle's guide
# says: Autoupdate carries one that macOS allows only with a provisioning profile.
# The app and the disk image are each notarized and stapled: the app once copied out has only its own ticket, and
# Sparkle takes a new update key only from a stapled image (docs/releasing.md, "Mac updates").
release-mac-signed: project
	@test -r "$(APP_STORE_CONNECT_KEY_PATH)" || { echo "Set APP_STORE_CONNECT_KEY_PATH to the .p8 file."; exit 1; }
	@test -n "$(APP_STORE_CONNECT_KEY_ID)" && test -n "$(APP_STORE_CONNECT_ISSUER_ID)" \
		|| { echo "Set APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID."; exit 1; }
	@test -n "$(DEVELOPMENT_TEAM)" || { echo "Set DEVELOPMENT_TEAM to the Apple team ID."; exit 1; }
	@test -n "$(SPARKLE_PUBLIC_KEY)" || { echo "Set SPARKLE_PUBLIC_KEY in the Makefile (docs/releasing.md, Mac updates)."; exit 1; }
	@mkdir -p build dist
	@set -eu; \
		identity=$$(security find-identity -v -p codesigning $(if $(MAC_SIGNING_KEYCHAIN),"$(MAC_SIGNING_KEYCHAIN)") | \
			awk -v team="$(DEVELOPMENT_TEAM)" '/"Developer ID Application: / && index($$0, " (" team ")\"") && !identity { identity = $$2 } END { print identity }'); \
		test -n "$$identity" || { echo "Install a valid Developer ID Application certificate and private key for the configured team."; exit 1; }; \
		$(MAC_XCODEBUILD) -configuration Release -destination 'generic/platform=macOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
			SPARKLE_PUBLIC_KEY="$(SPARKLE_PUBLIC_KEY)" \
			CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$$identity" DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" \
			OTHER_CODE_SIGN_FLAGS="--timestamp$(if $(MAC_SIGNING_KEYCHAIN), --keychain \"$(MAC_SIGNING_KEYCHAIN)\")" build; \
		staging=$$(mktemp -d "$(CURDIR)/build/mac-release.XXXXXX"); trap 'rm -rf "$$staging"' EXIT; \
		mkdir "$$staging/image"; app="$$staging/image/Kinofin.app"; dmg="$$staging/Kinofin.dmg"; ditto "$(RELEASE_APP)" "$$app"; \
		set -- --force --sign "$$identity" --options=runtime --timestamp $(if $(MAC_SIGNING_KEYCHAIN),--keychain "$(MAC_SIGNING_KEYCHAIN)"); \
		find "$$app/Contents/Frameworks" -depth -name Downloader.xpc -type d \
			-exec codesign "$$@" --preserve-metadata=entitlements {} +; \
		find "$$app/Contents/Frameworks" -depth \( -type d \( -name '*.framework' -o -name '*.app' -o -name '*.xpc' ! -name Downloader.xpc \) \
			-o -type f \( -name '*.dylib' -o -name Autoupdate \) \) -exec codesign "$$@" {} +; \
		codesign "$$@" --preserve-metadata=entitlements "$$app"; \
		codesign --verify --deep --strict "$$app"; \
		ditto -c -k --sequesterRsrc --keepParent "$$app" "$$staging/notarize.zip"; \
		notary_result="$$staging/notary.plist"; \
		notarize() { \
			file=$$1; \
			set -- --key "$(APP_STORE_CONNECT_KEY_PATH)" --key-id "$(APP_STORE_CONNECT_KEY_ID)" --issuer "$(APP_STORE_CONNECT_ISSUER_ID)"; \
			if xcrun notarytool submit "$$file" "$$@" --wait --output-format plist > "$$notary_result" && \
				[ "$$(plutil -extract status raw "$$notary_result" 2>/dev/null)" = Accepted ]; then \
				plutil -p "$$notary_result"; \
			else \
				plutil -p "$$notary_result" || :; \
				if submission_id=$$(plutil -extract id raw "$$notary_result" 2>/dev/null) && [ -n "$$submission_id" ]; then \
					xcrun notarytool log "$$submission_id" "$$@" || :; \
				fi; \
				echo "Mac notarization did not return Accepted." >&2; exit 1; \
			fi; \
		}; \
		notarize "$$staging/notarize.zip"; xcrun stapler staple "$$app"; \
		$(MAKE_DMG) "$$staging/image" "$$dmg"; \
		codesign --sign "$$identity" --timestamp $(if $(MAC_SIGNING_KEYCHAIN),--keychain "$(MAC_SIGNING_KEYCHAIN)") "$$dmg"; \
		notarize "$$dmg"; xcrun stapler staple "$$dmg"; \
		mv -f "$$dmg" "$(MAC_DMG)"
	@ls -lh $(MAC_DMG)

# Sparkle's feed, for the disk image the release publishes: the one version, its notes from NOTES and where to download it, all
# signed. The private key comes through standard input. The tool only warns when that key isn't the app's own, and then
# leaves the image's signature out.
appcast:
	@set -eu; staging=$$(mktemp -d "$(CURDIR)/build/appcast.XXXXXX"); trap 'rm -rf "$$staging"' EXIT; \
		cp "$(MAC_DMG)" "$$staging/Kinofin.dmg"; cp "$(NOTES)" "$$staging/Kinofin.md"; \
		build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - \
			--download-url-prefix "https://github.com/adriandlam/kinofin/releases/download/v$(VERSION)/" \
			--link https://kinofin.com/releases --embed-release-notes "$$staging"; \
		grep -q 'sparkle:edSignature=' "$$staging/appcast.xml" || { echo "The private key isn't the other half of SPARKLE_PUBLIC_KEY."; exit 1; }; \
		mv "$$staging/appcast.xml" dist/appcast.xml

# Sideloaders sign the app and its embedded widget when installing the IPA.
release-ipa: project
	$(IOS_XCODEBUILD) -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
	@mkdir -p dist
	@set -eu; staging=$$(mktemp -d); trap 'rm -rf "$$staging"' EXIT; \
		ditto "$(RELEASE_IOS_APP)" "$$staging/Payload/Kinofin-iOS.app"; \
		ditto -c -k --keepParent "$$staging/Payload" "$(IOS_IPA)"
	@ls -lh $(IOS_IPA)

TESTFLIGHT_ARCHIVE = build/Kinofin-iOS.xcarchive
TESTFLIGHT_EXPORT_OPTIONS = build/TestFlightExportOptions.plist

testflight: unlocked project
	@test -r "$(APP_STORE_CONNECT_KEY_PATH)" || { echo "Set APP_STORE_CONNECT_KEY_PATH to the .p8 file."; exit 1; }
	@test -n "$(APP_STORE_CONNECT_KEY_ID)" && test -n "$(APP_STORE_CONNECT_ISSUER_ID)" \
		|| { echo "Set APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID."; exit 1; }
	@test -n "$(DEVELOPMENT_TEAM)" || { echo "Set DEVELOPMENT_TEAM to the Apple team ID."; exit 1; }
	@test "$(BUILD)" -ge 24 2>/dev/null || { echo "Set BUILD to an integer of 24 or higher: TestFlight holds builds up to 23."; exit 1; }
	@mkdir -p build
	plutil -create xml1 "$(TESTFLIGHT_EXPORT_OPTIONS)"
	plutil -insert method -string app-store-connect "$(TESTFLIGHT_EXPORT_OPTIONS)"
	plutil -insert destination -string upload "$(TESTFLIGHT_EXPORT_OPTIONS)"
	plutil -insert signingStyle -string automatic "$(TESTFLIGHT_EXPORT_OPTIONS)"
	plutil -insert teamID -string "$(DEVELOPMENT_TEAM)" "$(TESTFLIGHT_EXPORT_OPTIONS)"
	plutil -insert manageAppVersionAndBuildNumber -bool NO "$(TESTFLIGHT_EXPORT_OPTIONS)"
	plutil -insert uploadSymbols -bool YES "$(TESTFLIGHT_EXPORT_OPTIONS)"
	$(IOS_DEVICE_XCODEBUILD) -configuration Release $(APP_STORE_CONNECT_AUTH) archive -archivePath "$(TESTFLIGHT_ARCHIVE)"
	xcodebuild -exportArchive -archivePath "$(TESTFLIGHT_ARCHIVE)" -exportOptionsPlist "$(TESTFLIGHT_EXPORT_OPTIONS)" \
		-exportPath build/TestFlight -allowProvisioningUpdates $(APP_STORE_CONNECT_AUTH)

# The number `testflight` uploaded, for the release workflow's public beta step.
build-number:
	@echo $(BUILD)

# Opens a window for about 15 s: scrolls 1,000 invented movies and prints the frame report.
frametest: dev-release
	"$(DEV_APP)/Contents/MacOS/Kinofin Dev" -KinofinLibrary synthetic:1000 -KinofinScrollTest YES -ApplePersistenceIgnoreState YES

# The build to use and to judge by: optimized (Release). `make build` stays Debug, compiled without optimization, for
# the quick check after a change. Quits any copy of Kinofin Dev already running first, never the released app: two
# running made an old build easy to test by mistake.
run: dev-release
	-pkill -f "/Kinofin Dev.app/Contents/MacOS/Kinofin Dev"
	open -n "$(DEV_APP)" --args $(ARGS)

dev-release: project
	$(XCODEBUILD) -configuration Release -destination 'platform=macOS,arch=arm64' $(DEV_BUILD_SETTINGS) build
	touch "$(DEV_APP)"

lint:
	bash scripts/lint.sh

format:
	swift format --in-place --recursive App Packages

clean:
	rm -rf build dist Kinofin.xcodeproj Packages/KinofinKit/.build

cert:
	scripts/make-signing-cert.sh

# A second checkout, ../kinofin-wt/<NAME>, that has its packages already: SwiftPM and Xcode unpack nothing there.
worktree:
	sh scripts/worktree.sh "$(NAME)"
