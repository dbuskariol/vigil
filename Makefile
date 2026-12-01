# Standardized local dev entrypoint for dbuskariol macOS apps.

APP_NAME  ?= Vigil
SCHEME    ?= $(APP_NAME)
XCODEPROJ ?= $(APP_NAME).xcodeproj
DERIVED   := $(HOME)/Library/Developer/Xcode/DerivedData/$(APP_NAME)
ARCH      := $(shell uname -m)
PREFIX    ?= /usr/local

.PHONY: generate build test run verify clean icon install uninstall

generate:
	@if [ -f project.yml ]; then xcodegen generate --spec project.yml; fi

build: generate
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Debug \
	  -destination "platform=macOS,arch=$(ARCH)" \
	  -derivedDataPath "$(DERIVED)/Debug" \
	  build

test: generate
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Debug \
	  -destination "platform=macOS,arch=$(ARCH)" \
	  -derivedDataPath "$(DERIVED)/Test" \
	  CODE_SIGNING_ALLOWED=NO \
	  test

run: build
	open "$(DERIVED)/Debug/Build/Products/Debug/$(APP_NAME).app"

verify: test
	git diff --check
	plutil -lint App/Info.plist
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Release \
	  -derivedDataPath "$(DERIVED)/ReleaseVerify" \
	  ARCHS="arm64 x86_64" \
	  ONLY_ACTIVE_ARCH=NO \
	  CODE_SIGNING_ALLOWED=NO \
	  CODE_SIGNING_REQUIRED=NO \
	  CODE_SIGN_IDENTITY="" \
	  build

clean:
	rm -rf "$(DERIVED)" dist .build App/AppIcon.icns App/AppIcon.iconset

# ---- App-specific CLI & asset targets ---------------------------------------

icon:
	swift Scripts/make_app_icon.swift

install:
	swift build -c release --product vigil
	install -d "$(PREFIX)/bin"
	install ".build/release/vigil" "$(PREFIX)/bin/vigil"

uninstall:
	rm -f "$(PREFIX)/bin/vigil"
