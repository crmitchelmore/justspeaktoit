import importlib.util
import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "validator", ROOT / "scripts/verify-keyboard-purpose-strings.py"
)
VALIDATOR = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VALIDATOR)


class KeyboardPurposeStringsTests(unittest.TestCase):
    def test_shared_plist_passes_for_both_capture_modes(self):
        for mode in ("handoff", "direct"):
            with self.subTest(mode=mode):
                VALIDATOR.validate(ROOT / "JustSpeakKeyboard/Info.plist")

    def test_missing_or_empty_purpose_strings_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Info.plist"
            for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"):
                for value in (None, "", "  ", 123):
                    with self.subTest(key=key, value=value):
                        info = plistlib.loads((ROOT / "JustSpeakKeyboard/Info.plist").read_bytes())
                        if value is None:
                            info.pop(key)
                        else:
                            info[key] = value
                        path.write_bytes(plistlib.dumps(info))
                        with self.assertRaises(ValueError):
                            VALIDATOR.validate(path)

    def test_release_workflow_uses_same_validator(self):
        workflow = (ROOT / ".github/workflows/release-ios.yml").read_text()
        self.assertIn('python3 scripts/verify-keyboard-purpose-strings.py "$KEYBOARD_PATH/Info.plist"', workflow)
        self.assertNotIn("Handoff-only keyboard unexpectedly declares", workflow)

    def run_capture_policy(self, manifest, **overrides):
        workflow = (ROOT / ".github/workflows/release-ios.yml").read_text()
        policy = workflow.split("- name: Select keyboard capture policy", 1)[1].split("- name:", 1)[0]
        script = textwrap.dedent(policy.split("run: |", 1)[1])
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            (base / "release-manifest.json").write_text(json.dumps(manifest))
            env = {
                **os.environ, "RELEASE_TRAIN": manifest["train"], "GITHUB_ENV": str(base / "env"),
                "GITHUB_OUTPUT": str(base / "output"), "RUNNER_TEMP": directory, "GITHUB_EVENT_NAME": "workflow_dispatch",
                "GITHUB_REF": "refs/heads/main", "GITHUB_SHA": "1" * 40, "BUNDLE_ID": "com.justspeaktoit.ios.alpha",
                "INTERNAL_PIN": manifest.get("internalAudiencePin", ""), "UPDATE_VERSION": "1.2.3",
                **overrides,
            }
            subprocess.run(["bash", "-e", "-c", script], cwd=base, check=True, env=env)
            flags = dict(line.split("=", 1) for line in (base / "env").read_text().splitlines())
            self.assertEqual(flags["TUIST_IOS_KEYBOARD_DIRECT_CAPTURE"], "0")
            web = flags["TUIST_IOS_KEYBOARD_WEB_CAPTURE"]
            self.assertEqual((base / "output").read_text(), f"web={web}\n")
            return web

    def test_only_matching_automatic_owner_dispatch_enables_web_capture(self):
        pin = "a" * 64
        update = {"train": "alpha", "alphaIOSOnly": True, "source": "1" * 40, "surfaces": {"ios": {"version": "1.2.3"}}}
        owner = {**update, "internalAudiencePin": "owner-auto." + pin}
        self.assertEqual(self.run_capture_policy(owner), "1")
        for manifest in ({"train": "alpha"}, {"train": "stable"}, update,
                         {**update, "internalAudiencePin": pin}, {**update, "internalAudiencePin": "owner-auto."}):
            with self.subTest(manifest=manifest):
                self.assertEqual(self.run_capture_policy(manifest), "0")
        for overrides in ({"GITHUB_REF": "refs/heads/other"}, {"GITHUB_SHA": "2" * 40}, {"GITHUB_EVENT_NAME": "push"},
                          {"INTERNAL_PIN": "owner-auto." + "b" * 64}, {"UPDATE_VERSION": ""}, {"UPDATE_VERSION": "1.2.4"},
                          {"RELEASE_TRAIN": "stable"}, {"BUNDLE_ID": "com.justspeaktoit.ios"}):
            with self.subTest(overrides=overrides), self.assertRaises(subprocess.CalledProcessError):
                self.run_capture_policy(owner, **overrides)
        for invalid in ({"alphaIOSOnly": False}, {"train": "stable"}):
            with self.subTest(invalid=invalid), self.assertRaises(subprocess.CalledProcessError):
                self.run_capture_policy({**owner, **invalid}, RELEASE_TRAIN="alpha")

    def run_preview_target_policy(self, train, source=ROOT):
        workflow = (ROOT / ".github/workflows/release-ios.yml").read_text()
        step = workflow.split("- name: Select Alpha preview targets", 1)[1].split("- name:", 1)[0]
        script = textwrap.dedent(step.split("run: |", 1)[1])
        with tempfile.TemporaryDirectory() as directory:
            env_file = Path(directory) / "env"
            subprocess.run(["bash", "-e", "-c", script], cwd=source, check=True,
                           env={**os.environ, "RELEASE_TRAIN": train, "GITHUB_ENV": str(env_file)})
            return dict(line.split("=", 1) for line in env_file.read_text().splitlines())

    def test_release_workflow_enables_watch_and_share_for_alpha_only(self):
        alpha = self.run_preview_target_policy("alpha")
        self.assertEqual(alpha["TUIST_WATCH_APP"], "1")
        self.assertEqual(alpha["TUIST_IOS_SHARE_EXTENSION"], "1")
        self.assertEqual(alpha["WATCH_APP_GROUP"], "group.com.justspeaktoit.watch.alpha")
        stable = self.run_preview_target_policy("stable")
        self.assertEqual(stable["TUIST_WATCH_APP"], "0")
        self.assertEqual(stable["TUIST_IOS_SHARE_EXTENSION"], "0")
        self.assertEqual(stable["WATCH_APP_REASON"], "Stable train")
        workflow = (ROOT / ".github/workflows/release-ios.yml").read_text()
        for flag in ("TUIST_WATCH_APP", "TUIST_IOS_SHARE_EXTENSION"):
            self.assertNotIn(f"{flag}: ", workflow.split("jobs:", 1)[0])

    def test_alpha_leaves_out_preview_targets_an_older_source_cannot_sign(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory)
            (source / "scripts").mkdir()
            (source / "scripts/verify-release-train-archive.py").write_text("# older verifier\n")
            (source / "Project.swift").write_text('bundleId: "com.justspeaktoit.ios.share"\n')
            resources = source / "Sources/SpeakCore/Resources"
            resources.mkdir(parents=True)
            shutil.copy(ROOT / "Sources/SpeakCore/Resources/ReleaseTrains.json", resources)
            alpha = self.run_preview_target_policy("alpha", source)
        self.assertEqual(alpha["TUIST_WATCH_APP"], "0")
        self.assertIn("predates", alpha["WATCH_APP_REASON"])
        self.assertEqual(alpha["TUIST_IOS_SHARE_EXTENSION"], "0")
        self.assertIn("predates", alpha["SHARE_EXTENSION_REASON"])
