.PHONY: client build-client test test-client

client:
	swift run --package-path apps/client Keymote

build-client:
	./apps/client/scripts/build-app.sh

test: test-client

test-client:
	swift test --package-path apps/client
