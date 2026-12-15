import importlib.util
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    "keyboard_capture", Path(__file__).resolve().parents[1] / "verify-keyboard-capture.py"
)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)
WEBKIT = {"/System/Library/Frameworks/WebKit.framework/WebKit"}


class KeyboardArchiveTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.bundle = Path(temp.name) / "Keyboard.appex"
        self.bundle.mkdir()
        (self.bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Keyboard"}))
        self.binary = self.bundle / "Keyboard"
        self.binary.write_bytes(bytes.fromhex("cffaedfe") + b"KeyboardHandoffController")

    def test_handoff_payload_and_existing_web_capture_payload(self):
        with patch.object(CHECK, "inspect_binary", return_value=set()) as inspect:
            CHECK.verify(self.bundle)
            inspect.assert_called_once_with(self.binary)
            with self.binary.open("ab") as stream:
                stream.write(b"https://keyboard.justspeaktoit.local/\0navigator.mediaDevices.getUserMedia")
            with self.assertRaisesRegex(ValueError, "getUserMedia"):
                CHECK.verify(self.bundle)

    def test_packaged_script_with_different_origin_is_rejected(self):
        (self.bundle / "capture.js").write_bytes("navigator.mediaDevices.getUserMedia".encode("utf-16-le"))
        with patch.object(CHECK, "inspect_binary", return_value=set()), self.assertRaisesRegex(ValueError, "capture.js"):
            CHECK.verify(self.bundle)

    def set_alpha_keyboard_identity(self):
        (self.bundle / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": "Keyboard", "CFBundleIdentifier": "com.justspeaktoit.ios.alpha.keyboard",
            "SpeakReleaseTrain": "alpha",
        }))

    def test_owner_preview_requires_alpha_binary_with_webkit_and_local_capture(self):
        payload = self.binary.read_bytes() + b"getUserMedia KeyboardWebAudioCapture WKWebView KeyboardParakeet"
        self.binary.write_bytes(payload)
        with self.assertRaisesRegex(ValueError, "Alpha keyboard identity"):
            CHECK.verify(self.bundle, expect_web=True)
        self.set_alpha_keyboard_identity()
        with patch.object(CHECK, "inspect_binary", return_value=set()), self.assertRaisesRegex(ValueError, "link WebKit"):
            CHECK.verify(self.bundle, expect_web=True)
        with patch.object(CHECK, "inspect_binary", return_value=WEBKIT):
            CHECK.verify(self.bundle, expect_web=True)
            with self.assertRaisesRegex(ValueError, "links WebKit"):
                CHECK.verify(self.bundle)
            for marker in (b"getUserMedia", b"KeyboardWebAudioCapture", b"WKWebView", b"KeyboardParakeet"):
                with self.subTest(marker=marker), self.assertRaisesRegex(ValueError, "missing " + marker.decode()):
                    self.binary.write_bytes(payload.replace(marker, b""))
                    CHECK.verify(self.bundle, expect_web=True)
            self.binary.write_bytes(payload)
            (self.bundle / "capture.js").write_bytes(b"getUserMedia")
            with self.assertRaisesRegex(ValueError, "capture.js"):
                CHECK.verify(self.bundle, expect_web=True)

    def test_unsigned_debug_preview_requires_a_referenced_dylib(self):
        self.set_alpha_keyboard_identity()
        code = self.bundle / "Keyboard.debug.dylib"
        code.write_bytes(self.binary.read_bytes() + b"getUserMedia KeyboardWebAudioCapture WKWebView KeyboardParakeet")
        with self.binary.open("ab") as stream:
            stream.write(b"@rpath/Keyboard.debug.dylib")
        dependencies = {self.binary: set(), code: WEBKIT}
        with patch.object(CHECK, "inspect_binary", side_effect=dependencies.__getitem__):
            with self.assertRaises(ValueError):
                CHECK.verify(self.bundle, expect_web=True)
            dependencies[self.binary].add("@rpath/Keyboard.debug.dylib")
            CHECK.verify(self.bundle, expect_web=True)
            with self.assertRaisesRegex(ValueError, "links WebKit"):
                CHECK.verify(self.bundle)

    def test_uninspectable_executable_fails(self):
        self.binary.write_bytes(b"")
        with self.assertRaisesRegex(ValueError, "not Mach-O"):
            CHECK.verify(self.bundle)

    def test_unrecognized_linker_output_fails_closed(self):
        result = subprocess.CompletedProcess([], 0, stdout="malformed load commands", stderr="")
        with patch.object(subprocess, "run", return_value=result), self.assertRaisesRegex(ValueError, "Cannot inspect"):
            CHECK.verify(self.bundle)

    @unittest.skipUnless(sys.platform == "darwin", "requires the Apple linker and otool")
    def test_stripped_macho_with_and_without_webkit(self):
        source = b"int main(void) { return 0; }"
        command = ["xcrun", "--sdk", "macosx", "clang", "-x", "c", "-", "-o", str(self.binary)]
        subprocess.run(command, input=source, check=True)
        subprocess.run(["xcrun", "strip", "-x", str(self.binary)], check=True)
        CHECK.verify(self.bundle)
        marker = b'__attribute__((used)) const char fixture[] = "navigator.mediaDevices.getUserMedia";\n'
        subprocess.run(command, input=marker + source, check=True)
        subprocess.run(["xcrun", "strip", "-x", str(self.binary)], check=True)
        with self.assertRaisesRegex(ValueError, "getUserMedia"):
            CHECK.verify(self.bundle)
        subprocess.run(command + ["-Wl,-needed_framework,WebKit"], input=source, check=True)
        subprocess.run(["xcrun", "strip", "-x", str(self.binary)], check=True)
        with self.assertRaisesRegex(ValueError, "links WebKit"):
            CHECK.verify(self.bundle)
        self.set_alpha_keyboard_identity()
        capture = b'__attribute__((used)) const char preview[] = "KeyboardWebAudioCapture WKWebView KeyboardParakeet";\n'
        subprocess.run(command + ["-Wl,-needed_framework,WebKit"], input=marker + capture + source, check=True)
        subprocess.run(["xcrun", "strip", "-x", str(self.binary)], check=True)
        CHECK.verify(self.bundle, expect_web=True)
