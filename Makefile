.PHONY: check lint test release
check: lint test release
lint:
	swift format lint --strict --recursive Package.swift Sources Tests
test:
	swift test
release:
	swift build -c release
	"$$(swift build -c release --show-bin-path)/whctl" --help
