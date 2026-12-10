.PHONY: build test format formatted lint check

build:
	swift build -c release

test:
	swift test

formatted:
	swiftlint --fix --quiet
	swiftformat .

format: formatted

lint:
	swiftformat --lint .
	swiftlint --strict --quiet
	shellcheck bin/rex-baguette

check: lint test
