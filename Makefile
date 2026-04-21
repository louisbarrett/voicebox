APP_NAME := voicebox
BUNDLE := $(APP_NAME).app
CONFIG := release
BUILD_DIR := .build/$(CONFIG)
EXECUTABLE := $(BUILD_DIR)/$(APP_NAME)

ICON_MASTER := icon_1024.png

.PHONY: all build bundle run fresh clean sdk-check icon help

all: bundle

build: sdk-check
	swift build -c $(CONFIG)

# Regenerate the 1024×1024 master icon from the speaking-head emoji 🗣️.
# Runs automatically if the PNG is missing; invoke directly to refresh.
icon:
	@swift scripts/make-icon.swift $(ICON_MASTER)

$(ICON_MASTER):
	@swift scripts/make-icon.swift $(ICON_MASTER)

bundle: build $(ICON_MASTER)
	@rm -rf $(BUNDLE)
	@mkdir -p $(BUNDLE)/Contents/MacOS
	@mkdir -p $(BUNDLE)/Contents/Resources
	@cp $(EXECUTABLE) $(BUNDLE)/Contents/MacOS/$(APP_NAME)
	@cp Info.plist $(BUNDLE)/Contents/Info.plist
	@# Build AppIcon.icns from the master PNG so Finder/Dock/menu-bar
	@# pick up the 🗣️ glyph. We rebuild it on every bundle so the icon
	@# tracks changes to icon_1024.png or make-icon.swift.
	@ICONSET="$$(mktemp -d -t voicebox-iconset)/AppIcon.iconset"; \
		mkdir -p "$$ICONSET"; \
		sips -z 16 16     $(ICON_MASTER) --out "$$ICONSET/icon_16x16.png"      > /dev/null; \
		sips -z 32 32     $(ICON_MASTER) --out "$$ICONSET/icon_16x16@2x.png"   > /dev/null; \
		sips -z 32 32     $(ICON_MASTER) --out "$$ICONSET/icon_32x32.png"      > /dev/null; \
		sips -z 64 64     $(ICON_MASTER) --out "$$ICONSET/icon_32x32@2x.png"   > /dev/null; \
		sips -z 128 128   $(ICON_MASTER) --out "$$ICONSET/icon_128x128.png"    > /dev/null; \
		sips -z 256 256   $(ICON_MASTER) --out "$$ICONSET/icon_128x128@2x.png" > /dev/null; \
		sips -z 256 256   $(ICON_MASTER) --out "$$ICONSET/icon_256x256.png"    > /dev/null; \
		sips -z 512 512   $(ICON_MASTER) --out "$$ICONSET/icon_256x256@2x.png" > /dev/null; \
		sips -z 512 512   $(ICON_MASTER) --out "$$ICONSET/icon_512x512.png"    > /dev/null; \
		cp $(ICON_MASTER) "$$ICONSET/icon_512x512@2x.png"; \
		iconutil --convert icns --output $(BUNDLE)/Contents/Resources/AppIcon.icns "$$ICONSET"; \
		rm -rf "$$(dirname "$$ICONSET")"
	@/usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" $(BUNDLE)/Contents/Info.plist 2>/dev/null \
		|| /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" $(BUNDLE)/Contents/Info.plist
	@/usr/libexec/PlistBuddy -c "Set :CFBundleIconName AppIcon" $(BUNDLE)/Contents/Info.plist 2>/dev/null \
		|| /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" $(BUNDLE)/Contents/Info.plist
	@codesign --force --deep --sign - $(BUNDLE)
	@echo "Built $(BUNDLE)"

run: bundle
	@# Make sure any running instance from a previous session is replaced
	@# so newly built permissions take effect.
	@pkill -x $(APP_NAME) 2>/dev/null || true
	@open $(BUNDLE)

# Clean + build + run. This is usually what you want after pulling or
# changing build flags, because an ad-hoc-signed rebuild invalidates
# previously granted Accessibility / Input Monitoring permissions.
fresh: clean bundle run

clean:
	@rm -rf .build $(BUNDLE)

# Warn (but don't fail) when the active SDK is too old to provide the
# Apple Speech frameworks. Keeps the build readable and points the user
# at the fix.
sdk-check:
	@sdk_version=$$(xcrun --show-sdk-version 2>/dev/null || echo "unknown"); \
	major=$$(echo $$sdk_version | cut -d. -f1); \
	if [ "$$major" != "unknown" ] && [ "$$major" -lt 26 ] 2>/dev/null; then \
		echo ""; \
		echo "  !! voicebox requires the macOS 26 SDK or newer (active SDK: $$sdk_version)."; \
		echo "     Fix:  sudo rm -rf /Library/Developer/CommandLineTools"; \
		echo "           sudo xcode-select --install"; \
		echo "     Or install Xcode 17+ and run:"; \
		echo "           sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"; \
		echo ""; \
	fi

help:
	@echo "voicebox build targets:"
	@echo "  make                    build .app (requires the macOS 26 SDK)"
	@echo "  make run                build + launch"
	@echo "  make fresh              clean + build + launch"
	@echo "  make clean              remove .build/ and .app bundle"
	@echo "  make icon               regenerate icon_1024.png from 🗣️"
	@echo "  make sdk-check          verify active SDK supports Apple Speech"
