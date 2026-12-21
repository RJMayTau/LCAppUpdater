# LCAppUpdater — convenience targets (macOS + Xcode required).
.PHONY: build test clean
build:
	sh Build/build.sh
test:
	sh Tests/run_tests.sh
clean:
	rm -rf dist
