# Just Speak to It website

Static HTML, CSS and JavaScript for [justspeaktoit.com](https://justspeaktoit.com). No framework or runtime dependencies. Typography uses Cabinet Grotesk and General Sans from Fontshare, with local fallbacks.

## Development and checks

```sh
cd landing-page
bun run dev                     # http://localhost:3000
npm test                        # architecture-aware download behaviour
npm run build                   # complete deployable site in dist/
```

Without Bun, run `npm run build` and then `python3 -m http.server 3000 --directory landing-page/dist` from the repository root. The source pages hold `chrome.mjs` markers, so serve the built copy rather than the source. Python's server does not emulate Cloudflare's extensionless `/privacy` route or `_redirects`; use `/privacy.html` locally.

Check desktop and mobile layouts (360 px to wide desktop, no horizontal scroll), full-size screenshot links, reduced motion, keyboard focus order, images and the console. Verify explicit Apple Silicon/Intel links and automatic architecture selection. With JavaScript disabled every section still reads, the hero example still shows its sentence, and automatic downloads default safely to the universal build.

## Deployment

`.github/workflows/deploy-landing-page.yml` tests and builds the site, then publishes `landing-page/dist/` to the existing Cloudflare Pages project `justspeaktoit` when website changes merge to `main`. Normal repository PR/review gates apply. Cloudflare serves `privacy.html` at `/privacy`; `_redirects` preserves the Mac downloads and Sparkle feeds. `.well-known/` contains the existing Apple association and Tesla public-key files. `npm run build` copies the complete set of public assets for standalone deployments.

## Content maintenance

Cache policy lives in `_headers`, including explicit HTML/CSS/JS revalidation. Production builds also fingerprint the stylesheet filename and rewrite its HTML reference, so a cached older CSS response cannot break a newly deployed layout. The old `_routes.json` is deliberately excluded: it contains a `routes`/`headers` shape, but Cloudflare uses that filename for Functions `include`/`exclude` routing, not static response headers. This site has no Functions. See [Cloudflare routing](https://developers.cloudflare.com/pages/functions/routing/) and [headers](https://developers.cloudflare.com/pages/configuration/headers/).

- `index.html`: content and unified download section across Mac, iOS, Android, Linux and Windows.
- `chrome.mjs`: the header and footer of every page, the clip `<video>` markup and the Stable Mac version shown beside its download. `build.mjs` and `serve.ts` replace each page's `<!-- partial:… -->`, `<!-- clip:… -->` and `<!-- stable:… -->` markers from it. Update `stable` when a Stable Mac release is published; Alpha builds never change it.
- `partials/document.css`: the shared reading-column style of the privacy and support pages.
- `styles/*.css`: the stylesheet, one file per page section (design tokens, base typography, then each section in page order). `stylesheet.mjs` lists them in cascade order; the build and preview server publish them concatenated as `/site.css`.
- `download-architecture.js`: existing architecture detection and safe universal fallback.
- `clips.js`: light/dark variant selection and deferred poster loading for narrated clips.
- `images/`: actual Mac, iPhone, Linux and Windows captures and narrated clips.
- `qa/`: the owner's noindex manual QA checklist at `/qa`, rendered at build time from `Docs/manual-checks.yml`; see `Docs/manual-qa.md`.

## Claims and their sources

Every product claim on the page is traceable to code or a doc in this repository. Rewrite the source alongside the claim, never the claim alone.

| Section | Sourced from |
| --- | --- |
| Hero, "How it works" | `Sources/SpeakHotKeys/HotKeyTypes.swift` (Fn / custom shortcut, hold + double-tap), `Sources/SpeakApp/Output/TextOutput.swift` and `Docs/mac-background-hotkeys-and-output.md` (captured target, clipboard restore, direct-download Accessibility vs sandboxed clipboard) |
| "No middleman server" | `Sources/SpeakCore/Credentials/Apple/SecureStorage.swift`, `Sources/SpeakCore/Transcription/ModelCredentialRequirement.swift`, `Sources/SpeakCore/LocalModels/AppleLocalModels.swift`, `Sources/SpeakApp/LocalModels/FluidAudioModelManager.swift`, `Docs/windows-runtime-bundle.md`, `Docs/linux-packaging.md`, `Docs/PRIVACY.md` |
| Models | `Sources/SpeakCore/ModelCatalog.swift` (live streaming, batch recorded files, post-processing), `Sources/SpeakApp/TextToSpeech/TTSProtocol.swift` (TTS providers and system voices) |
| iPhone &amp; iPad | `Sources/SpeakiOS/Activity/TranscriptionIntents.swift`, `JustSpeakToItWidgetExtension/` (Control Center control, Live Activity with a working Stop), `Sources/SpeakiOS/Settings/AppSettings.swift` and `Sources/SpeakiOS/Views/Settings/HardwareTriggerSettingsView.swift` (Hardware Trigger destinations), `Sources/SpeakCore/Capture/HandsFreeDictation.swift` |
| Automation | `Docs/automation.md`, `Sources/SpeakAutomationKit/`, `Sources/SpeakiOS/Services/CaptureDeepLink.swift` |
| Download | `README.md` (Mac Stable DMGs, Homebrew cask), `Config/ReleasePipeline.json` (`apple.stable.ios`, the public App Store listing id6758528955), `Docs/linux-packaging.md` and `landing-page/_worker.js` (`/linux/flatpak`), `Docs/windows-runtime-bundle.md` and `landing-page/_worker.js` (`/alpha/download/windows-x64`, `/alpha/download/windows-arm64`) |

If `ModelCatalog.swift` or `TTSProtocol.swift` gains or loses a provider, update the provider chips to match.

## Deliberately not on the page

These exist in the tree but are flagged off, unverified, or not user-reachable. Do not add them without new evidence:

- Apple Watch app and complication (`TUIST_WATCH_APP` off by default).
- The iOS custom keyboard — issue #661 still has the physical-device matrix open — and in particular direct in-extension capture (`TUIST_IOS_KEYBOARD_DIRECT_CAPTURE` defaults to 0).
- The iOS home-screen widget, which is still Xcode's template.
- A share extension or share-sheet audio import: no such target exists. The Shortcuts action *Transcribe Audio File* is the real path.
- An Alpha release channel for Mac. `appcast.xml` and `appcast-arm64.xml` are architecture feeds, not quality channels.
- Live provider credit or balance display. Onboarding shows static free-tier text; cost is estimated locally.
- Mac App Store availability: that build is retired. The iOS App Store link is verified; add Apple store badges only after checking their usage terms.
- Android downloads until a public Android release artefact is published.
- Mac to iPhone history sync: the two platforms use different CloudKit containers, so sync is within a platform family. *Send to Mac* is the cross-device path that genuinely works.

All brand icons come from `scripts/assets/generate-icon.swift`. See `Resources/Brand/README.md` for native sizes, appearance variants and regeneration. The SVG favicon is also used as the header/footer and privacy-page mark; PNG fallbacks, an Apple touch icon and a web manifest cover browser and Home Screen surfaces.
