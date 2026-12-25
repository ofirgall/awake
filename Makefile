APP := build/Awake.app
VERSION := $(shell git describe --tags --always --dirty 2>/dev/null || echo 0)

.PHONY: build bundle install test clean

build:
	swift build -c release

bundle: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp "$$(swift build -c release --show-bin-path)/Awake" $(APP)/Contents/MacOS/Awake
	sed "s/@VERSION@/$(VERSION)/g" Info.plist > $(APP)/Contents/Info.plist
	codesign --force -s - $(APP)

install: bundle
	rm -rf /Applications/Awake.app
	ditto $(APP) /Applications/Awake.app

test:
	swift test

clean:
	rm -rf .build build
