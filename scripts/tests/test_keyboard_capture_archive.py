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
        with patch.object(CHECK, "inspect_binary") as inspect:
            CHECK.verify(self.bundle)
            inspect.assert_called_once_with(self.binary)
            with self.binary.open("ab") as stream:
                stream.write(b"https://keyboard.justspeaktoit.local/\0navigator.mediaDevices.getUserMedia")
            with self.assertRaisesRegex(ValueError, "getUserMedia"):
                CHECK.verify(self.bundle)

    def test_packaged_script_with_different_origin_is_rejected(self):
        (self.bundle / "capture.js").write_bytes("navigator.mediaDevices.getUserMedia".encode("utf-16-le"))
        with patch.object(CHECK, "inspect_binary"), self.assertRaisesRegex(ValueError, "capture.js"):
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
