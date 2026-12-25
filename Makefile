.PHONY: build release test test-bridge run bundle helper verify-release clean

build:
	swift build

release:
	swift build -c release

test:
	swift test

test-bridge:
	./scripts/test-bridge.sh

run:
	swift run CastDock

helper:
	./scripts/build-uxplay.sh

bundle:
	./scripts/build-app.sh

verify-release:
	./scripts/verify-release.sh

clean:
	swift package clean
	rm -rf dist build
