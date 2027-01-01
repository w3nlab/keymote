.PHONY: client build-client test test-client

client:
	./src/scripts/build-asr.sh "$(CURDIR)/src/.build/asr"
	./src/scripts/build-language.sh "$(CURDIR)/src/.build/asr" -
	swift run --package-path src Keymote

build-client:
	./src/scripts/build-app.sh

test: test-client
test-client:
	swift test --package-path src
