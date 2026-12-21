.PHONY: check lint test release demo
check: lint test demo
lint:
	swift format lint --strict --recursive Package.swift Sources Tests
test:
	swift test
release:
	swift build -c release
	"$$(swift build -c release --show-bin-path)/whctl" --help
demo: release
	sh Examples/preview.sh "$$(swift build -c release --show-bin-path)/whctl"
