# PR #1169 mobile browser validation

Source commit: `b03daf9414510e2c13de688ff82216dc4320b317`.

The production `server/chat.html`, chat assets and `FrontendServer` were served locally with the existing `FakeRuntime` and `FakeTokenizer` test fixtures. No model was loaded. The sample response in these screenshots comes from the fixture.

Chromium mobile emulation used touch input and explicit safe-area overrides. This checks layout and computed field sizes; it does not substitute for physical iOS Safari or software-keyboard testing.

## Results

- Eight viewport configurations passed: 390×844 portrait, 812×375 landscape, 844×390 with left-only and right-only horizontal insets, 667×375 narrow landscape, 320×568 small phone, 1024×768 tablet, and 1280×800 desktop.
- Portrait-to-landscape rotation preserved the conversation and recomputed the safe-area layout.
- All touch fields computed to 16px, including the composer, API-key field, and thinking select. Desktop field sizes were preserved.
- Composer and sidebar controls stayed within the emulated safe areas, including with the sidebar collapsed. No horizontal page overflow was detected.
- The actual 401 challenge, API-key entry, authenticated model catalog, streamed chat response, and sidebar open/close controls were exercised. The key remained absent from localStorage. No JavaScript page errors occurred.
- All 47 focused Python tests passed, covering the two startup warnings, chat, and server access.
- Architecture checks passed on a clean temporary copy of all tracked sources with the mobile CSS changes.
- The full startup suite's four engine-refusal subcase failures were previously reproduced on both PR head and base main. Full Metal/native builds were not rerun locally.

`browser-results.json` contains the viewport dimensions, safe-area insets, computed font sizes, and measured bounds for each browser configuration. The PNG files are browser screenshots; `mobile-browser-preview.png` combines them with labels.
