# Override with a shell-quoted file list to check only changed Swift files.
SWIFT_FILES ?= .

SHELL := /bin/bash

SCHEME ?= TaskLoom-Package
IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 18 Pro,OS=27.3
TVOS_DESTINATION ?= platform=tvOS Simulator,name=Apple TV 4K (4th generation),OS=27.3
WATCHOS_DESTINATION ?= platform=watchOS Simulator,name=Apple Watch Series 12 (46mm),OS=27.3
VISIONOS_DESTINATION ?= platform=visionOS Simulator,name=Apple Vision Pro,OS=27.3

.PHONY: test test-swift test-macos test-linux test-ios test-tvos test-watchos test-visionos test-apple documentation test-documentation-samples

test test-swift test-macos:
	swift test

test-linux:
	docker run --rm -v "$(CURDIR):/workspace" -w /workspace swift:6.4 swift test --scratch-path .build/linux

test-ios:
	xcodebuild test -scheme "$(SCHEME)" -destination "$(IOS_DESTINATION)"

test-tvos:
	xcodebuild test -scheme "$(SCHEME)" -destination "$(TVOS_DESTINATION)"

test-watchos:
	xcodebuild test -scheme "$(SCHEME)" -destination "$(WATCHOS_DESTINATION)"

test-visionos:
	xcodebuild test -scheme "$(SCHEME)" -destination "$(VISIONOS_DESTINATION)"

test-apple:
	$(MAKE) test-macos
	$(MAKE) test-ios
	$(MAKE) test-tvos
	$(MAKE) test-watchos
	$(MAKE) test-visionos

documentation:
	bash scripts/build-documentation.sh

test-documentation-samples:
	python3 scripts/test-documentation-samples.py

.PHONY: setup format lint

setup:
	brew bundle install
	mint bootstrap
	lefthook install

format:
	mint run --no-install nicklockwood/SwiftFormat $(SWIFT_FILES) --config .swiftformat --quiet
	mint run --no-install realm/SwiftLint lint --config .swiftlint.yml --fix --quiet --force-exclude $(SWIFT_FILES)

lint: lint-workflows
	mint run --no-install realm/SwiftLint lint --config .swiftlint.yml --quiet --force-exclude $(SWIFT_FILES)

.PHONY: lint-workflows

lint-workflows:
	actionlint
