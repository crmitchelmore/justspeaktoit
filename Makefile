SWIFT_FLAGS ?=
BENCH_ARGS ?=
ARCHIVE_PATH ?= ~/Desktop/JustSpeakToIt.xcarchive
EXPORT_PATH ?= ~/Desktop/JustSpeakToIt-AppStore
# Provisioning profile used for Mac App Store manual signing. Project.swift only applies
# manual signing when TUIST_MAC_PROFILE_NAME is set — Tuist forwards only TUIST_-prefixed
# variables into manifest evaluation, so a plain MAC_PROFILE_NAME in the shell would be
# dropped. Accept either spelling here and forward it explicitly.
MAC_PROFILE_NAME ?=
TUIST_MAC_PROFILE_NAME ?= $(MAC_PROFILE_NAME)

.DEFAULT_GOAL := run

.PHONY: help
help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*##' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*##"}; {printf "%-12s %s\n", $$1, $$2}'

.PHONY: run
run: ## Build (if needed) and launch the app
	swift run $(SWIFT_FLAGS) SpeakApp

.PHONY: build
build: ## Build the app in debug configuration
	swift build $(SWIFT_FLAGS)

.PHONY: clean
clean: ## Remove build artifacts
	swift package clean

.PHONY: rebuild
rebuild: ## Clean and then build from scratch
	swift package clean
	swift build $(SWIFT_FLAGS)

.PHONY: test
test: ## Execute the test suite
	swift test $(SWIFT_FLAGS)

.PHONY: test-release
test-release: ## Run tests in release configuration
	swift test -c release $(SWIFT_FLAGS)

.PHONY: test-all
test-all: test test-release ## Run tests in both debug and release

.PHONY: test-tooling
test-tooling: ## Run all Node, Ruby, Python and release-config tooling tests (Python across processes; JSTI_TEST_JOBS=1 for serial)
	node --test scripts/tests/*.test.mjs
	node --test .github/scripts/dependabot-merge.test.mjs
	ruby scripts/tests/release_apple_test.rb
	ruby scripts/tests/internal_alpha_audience_test.rb
	ruby scripts/tests/apple_reconciliation_test.rb
	ruby scripts/tests/mac_review_notes_test.rb
	ruby scripts/tests/apple_release_credentials_test.rb
	ruby scripts/tests/create_ios_app_store_profile_test.rb
	ruby scripts/tests/ensure_ios_app_store_profile_test.rb
	ruby scripts/tests/testflight_testers_test.rb
	python3 scripts/ci/parallel-unittest.py -s scripts/tests -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/linux-local-runtime -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/windows-local-runtime -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/windows-bundle -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/windows-cross -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/windows-cloudkit -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/desktop-analytics -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/windows-package -p 'test_*.py' -v
	python3 -B scripts/ci/parallel-unittest.py -s scripts/migration -p 'test_*.py' -v
	python3 scripts/generate-release-train-config.py --check

.PHONY: release
release: ## Build optimized release binary
	swift build -c release $(SWIFT_FLAGS)

.PHONY: verify
verify: release ## Build release binary and verify it launches
	chmod +x scripts/verify-launch.sh
	./scripts/verify-launch.sh .build/release/SpeakApp

.PHONY: install-verify
install-verify: release ## Build release, install to /Applications, launch and verify
	@echo "Installing to /Applications/JustSpeakToIt-Dev.app..."
	rm -rf /Applications/JustSpeakToIt-Dev.app
	mkdir -p /Applications/JustSpeakToIt-Dev.app/Contents/MacOS
	cp .build/release/SpeakApp /Applications/JustSpeakToIt-Dev.app/Contents/MacOS/JustSpeakToIt
	cp -r .build/release/SpeakApp.app/Contents/Info.plist /Applications/JustSpeakToIt-Dev.app/Contents/ 2>/dev/null || true
	chmod +x scripts/verify-launch.sh
	./scripts/verify-launch.sh /Applications/JustSpeakToIt-Dev.app
	@echo "✅ Install verification passed"

.PHONY: preflight
preflight: test-all verify ## Full pre-release check (tests + launch verification)

.PHONY: lint
lint: ## Run strict SwiftLint (isolated Tooling graph), accessibility, iOS device-copy and App Intents term checks
	./scripts/swiftlint.sh lint --strict
	python3 scripts/accessibility/check-apple-accessibility.py
	python3 scripts/ios/check-device-copy.py
	python3 scripts/ios/check-app-intents-terms.py

# CI parity: ci.yml's Lint job and scripts/pre-pr both run exactly this target.
.PHONY: ci-lint
ci-lint: ## Run the CI Lint job: whole-repo strict SwiftLint, quality checks, suppression ratchet, tooling pins and tests
	$(MAKE) lint
	$(MAKE) quality
	python3 scripts/ci/lint-suppression-ratchet.py
	python3 scripts/ci/check-benchmark-runtime-pin.py
	git diff --exit-code Tooling/Package.resolved
	$(MAKE) test-tooling

# CI parity: ci.yml's Portable Swift (Linux) job and scripts/pre-pr (via scripts/linux-precheck) run this.
.PHONY: ci-portable-linux
ci-portable-linux: ## Run the CI Portable Swift (Linux) job's build and tests (Linux only; see scripts/linux-precheck)
	scripts/ci-portable-linux.sh

.PHONY: lint-accessibility
lint-accessibility: ## Check Apple SwiftUI controls have accessible names and identifiers
	python3 scripts/accessibility/check-apple-accessibility.py

.PHONY: quality
quality: ## Zero-violation SwiftFormat, Ruff, ShellCheck and actionlint over the whole repository
	python3 scripts/quality check --all

.PHONY: fix
fix: ## Autofix the files changed against origin/main (scripts/pre-pr runs this first)
	python3 scripts/quality fix

.PHONY: format
format: ## Autofix the whole repository (SwiftFormat, SwiftLint --fix, Ruff, ESLint)
	python3 scripts/quality fix --all

.PHONY: update-tooling
update-tooling: ## Intentionally upgrade the lint toolchain pinned in Tooling/Package.resolved
	swift package --package-path Tooling update

.PHONY: verify-checksums
verify-checksums: ## Verify binary XCFramework and package checksums
	./scripts/dev/verify-checksums.sh

.PHONY: bench
bench: ## Run the isolated local-transcription benchmark (pass arguments with BENCH_ARGS)
	swift run --package-path Benchmarks/LocalTranscription local-transcription-benchmark $(BENCH_ARGS)

.PHONY: install-hooks
install-hooks: ## Install the opt-in pre-push hook that runs scripts/pre-pr
	./scripts/install-pre-pr-hook --chain

.PHONY: pre-pr
pre-pr: ## Run what the CI Gate's pull-request jobs would run for the changes against origin/main
	./scripts/pre-pr $(PRE_PR_ARGS)

.PHONY: xcode
xcode: ## Generate and open Xcode workspace
	tuist generate
	open "Just Speak to It.xcworkspace"

.PHONY: archive
archive: ## Create Xcode archive of the direct/Developer ID flavour
	@echo "Generating direct flavour (TUIST_APP_STORE=0)..."
	TUIST_APP_STORE=0 tuist generate --no-open
	@echo "Creating archive at $(ARCHIVE_PATH)..."
	xcodebuild -workspace "Just Speak to It.xcworkspace" \
		-scheme "SpeakApp" \
		-configuration Release \
		-archivePath $(ARCHIVE_PATH) \
		archive
	@echo "Archive created at $(ARCHIVE_PATH)"

.PHONY: paid-access-test-build
paid-access-test-build: ## Build a local direct-download app with paid access explicitly enabled
	@echo "Generating Chris/internal paid-access flavour..."
	TUIST_PAID_ACCESS=1 TUIST_APP_STORE=0 tuist generate --no-open
	xcodebuild -workspace "Just Speak to It.xcworkspace" \
		-scheme "SpeakApp" \
		-configuration Debug \
		-destination "platform=macOS" \
		-derivedDataPath .build/paid-access-test \
		build
	@echo "Paid-access test app: .build/paid-access-test/Build/Products/Debug/JustSpeakToIt.app"

.PHONY: archive-appstore
archive-appstore: ## Regenerate the App Store flavour and create its Xcode archive
	@echo "Generating App Store flavour (TUIST_APP_STORE=1)..."
	@if [ -z "$(TUIST_MAC_PROFILE_NAME)" ]; then \
		echo "⚠️  No MAC_PROFILE_NAME set: generating with automatic signing."; \
		echo "   For a distributable archive run: make archive-appstore MAC_PROFILE_NAME=\"<profile name>\""; \
	fi
	TUIST_APP_STORE=1 TUIST_MAC_PROFILE_NAME="$(TUIST_MAC_PROFILE_NAME)" tuist generate --no-open
	@echo "Creating archive at $(ARCHIVE_PATH)..."
	xcodebuild -workspace "Just Speak to It.xcworkspace" \
		-scheme "SpeakApp" \
		-configuration Release \
		-archivePath $(ARCHIVE_PATH) \
		archive
	@echo "Archive created at $(ARCHIVE_PATH)"

.PHONY: export-appstore
export-appstore: archive-appstore ## Archive the App Store flavour and export it for submission
	@echo "Exporting for App Store..."
	xcodebuild -exportArchive \
		-archivePath $(ARCHIVE_PATH) \
		-exportOptionsPlist Config/ExportOptions-AppStore.plist \
		-exportPath $(EXPORT_PATH)
	@echo "Exported to $(EXPORT_PATH)"

.PHONY: version
version: ## Display current version
	@cat VERSION
