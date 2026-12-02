"""Guard the specific native SwiftPM failure that permits moving a fresh .build."""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest


script = Path(__file__).resolve().parents[1] / "ci" / "windows" / "build-native.py"
spec = importlib.util.spec_from_file_location("windows_native_build", script)
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class RecoveryGateTests(unittest.TestCase):
    def test_requires_exact_cocoa_code_underlying_error_and_file_field(self):
        path = Path(r"D:\a\repo\.build\SpeakAutomationKit.build\output-file-map.json")
        field = b"NSFilePath=" + os.fsencode(path)
        error = b"NSUnderlyingError=Win32Error(code: 50)"
        for cocoa, fields, accepted in [
            (512, [field, error], True),
            (512, [error, b"NSURL=file:///test", field], True),
            (512, [field + b".bak", error], False),
            (512, [b"NSFilePath=other", b"NSURL=" + os.fsencode(path), error], False),
            (5120, [field, error], False),
            (512, [field, b"NSUnderlyingError=Win32Error(code: 500)"], False),
        ]:
            with self.subTest(cocoa=cocoa, fields=fields):
                line = (f'error: Error Domain=NSCocoaErrorDomain Code={cocoa} "(null)"UserInfo={{'.encode()
                        + b", ".join(fields) + b"}\r\n")
                self.assertEqual(build.is_output_map_error(line, path), accepted)

    def test_alternate_probe_requires_a_populated_output_map(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "output-file-map.json"
            self.assertFalse(build.valid_output_map(path))
            for content in [b"", b"{", b"{}", b"[]", b'{"f.swift":{}}', b'{"f.swift":"invalid"}']:
                with self.subTest(content=content):
                    path.write_bytes(content)
                    self.assertFalse(build.valid_output_map(path))
            path.write_bytes(b'{"":{"dependencies":"master.d"},"f.swift":{"object":"f.obj"}}')
            self.assertTrue(build.valid_output_map(path))


if __name__ == "__main__":
    unittest.main()
