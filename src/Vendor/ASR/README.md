# macOS arm64 recognition runtimes

The application bundles signed native helpers. Each one links only its own runtime. The model files are downloaded separately. The normal build needs Xcode command line tools and no Rust or Python environment. Keep the headers, binaries, notices and checksums together when updating.

* [speech.cpp 0.20.3](https://github.com/nyosegawa/speech.cpp/releases/tag/v0.20.3), macOS arm64 Metal ZIP, SHA-256 `5e572f8b8fa0c000ada1bebea43a8afb4155fc99d570368375d26d4fe4d8ed22`. Copy speech.h and libspeech.4.dylib. GGML is built into this library.
* [sherpa-onnx v2.0.4](https://github.com/k2-fsa/sherpa-onnx/tree/v2.0.4), header sherpa-onnx/c-api/c-api.h. Copy libsherpa-onnx-c-api.dylib and libonnxruntime.dylib from sherpa_onnx_core-2.0.4-py3-none-macosx_11_0_arm64.whl, SHA-256 `e5ee190b0ec1ffb00b8bacb1b4b3aed1ad6ae4d4d16b9a4f245244cfe9c18e4a`.
* [TinyASR c2e03f2](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84), Rust 1.101.0 on Apple Silicon. Copy include/tinyasr.h. Build from that checkout with the following commands and copy the resulting library into lib/.

```sh
cargo build --offline --release --features c-api
clang -arch arm64 -mmacosx-version-min=15.0 -dynamiclib \
  -Wl,-force_load,"$PWD/target/release/libtinyasr.a" \
  -Wl,-exported_symbol,'_tinyasr_*' -Wl,-dead_strip \
  -Wl,-install_name,@rpath/libtinyasr.dylib \
  -framework Security -framework CoreFoundation -o libtinyasr.dylib
```

The worker receives file paths, device, language and beam width at startup. Each request is a pair of little-endian UInt32 byte lengths followed respectively by mono 16 kHz Float32 samples and a UTF-8 prompt. The worker replies with a length-prefixed UTF-8 ready message or transcription. EOF ends the session. A failed process is discarded. No server, shell command, microphone permission or external network access is needed by the helpers.
