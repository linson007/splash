# PR #1169 macOS WebView regression

Source commit: `b03daf9414510e2c13de688ff82216dc4320b317`.
System: macOS 27.0.1, build 26A434, Apple silicon.

## Native WKWebView checks

A temporary Swift/AppKit harness loaded the production server chat page in the Mac's actual `WKWebView` using the system WebKit framework and a nonpersistent data store. The production `FrontendServer` and assets ran locally over HTTP with the existing `FakeRuntime` and `FakeTokenizer` fixtures. No model was loaded.

Six configurations passed: 1280×800 light, 1024×768 dark, 800×600, 721×640, 720×640, and 640×720. A live resize from 1280 to 640 and back to 1280 preserved the conversation and recalculated the layout.

The checks covered the real 401 challenge, API-key entry and authenticated catalog request, keyboard Enter submission, streamed Markdown rendering, composer focus, sidebar collapse/reopen, new chat, reopening history, composer centering and bounds, usable text-input width, no horizontal page overflow, correct light/dark appearance, absence of the key from localStorage, no JavaScript errors, and no unexpected WebKit content-process termination.

Desktop composer/API-key/select font sizes remained 15/12/13px. All three fields became 16px at narrow widths, as intended.

## Native app regression suite

The app's separate transcript WebView was exercised with:

```sh
SDKROOT=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk swift test --package-path app --no-parallel --filter TranscriptTests
```

29 tests passed: 28 transcript/Markdown tests and one WebPage process-recovery test. Two optional snapshot-only tests were skipped because their snapshot-output environment variable was not set. Covered safe rendering, Markdown, streaming, keyboard handoff, follow/scroll behavior, long conversations, view reuse, and WebKit process recovery.

All nine active CI checks on the PR commit also passed, including the complete desktop app job. No source changes were needed after this regression pass.

`mac-webview-results.json` records the measurements. The PNGs came from native `WKWebView.takeSnapshot`; the overview adds labels and scales the individual captures. This is actual macOS WebKit, rather than Chromium or mobile emulation. Physical iOS Safari remains untested.
