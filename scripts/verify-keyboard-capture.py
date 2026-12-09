#!/usr/bin/env python3
"""Verify the app-owned capture policy on the packaged keyboard, before export."""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

MACH_MAGICS = {
    bytes.fromhex(value)
    for value in ("feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca")
}
CAPTURE_MARKERS = (b"getUserMedia", b"KeyboardWebAudioCapture", b"WKWebView")


def inspect_binary(path):
    # Ask Apple's parser about all slices, including weak framework dependencies.
    result = subprocess.run(
        ["xcrun", "otool", "-arch", "all", "-L", str(path)], capture_output=True, text=True, check=True
    )
    header = re.compile(re.escape(str(path)) + r"(?: \(architecture [^()]+\))?:")
    lines = result.stdout.splitlines()
    if result.stderr.strip() or not lines or not header.fullmatch(lines[0]):
        raise ValueError(f"Cannot inspect Mach-O dependencies of {path.name}")
    for line in lines[1:]:
        if header.fullmatch(line):
            continue
        if not line[:1].isspace() or "(compatibility version " not in line:
            raise ValueError(f"Unexpected Mach-O dependency output for {path.name}")
        if "/WebKit.framework/" in line:
            raise ValueError(f"{path.name} links WebKit")


def verify(bundle):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    name = info["CFBundleExecutable"]
    if not isinstance(name, str) or not name or Path(name).name != name:
        raise ValueError("Invalid keyboard executable name")
    executable = bundle / name
    with executable.open("rb") as stream:
        if stream.read(4) not in MACH_MAGICS:
            raise ValueError("Keyboard executable is not Mach-O")

    for path in bundle.rglob("*"):
        if not path.is_file():
            continue
        data = path.read_bytes()
        if data[:4] in MACH_MAGICS:
            inspect_binary(path)
        # Search the executable, embedded frameworks and packaged scripts. The
        # page origin can change without changing the media API or WebKit class.
        for marker in CAPTURE_MARKERS:
            if marker in data or marker.decode("ascii").encode("utf-16-le") in data:
                raise ValueError(f"{path.relative_to(bundle)} contains {marker.decode('ascii')}")


if __name__ == "__main__":
    try:
        verify(Path(sys.argv[1]))
    except (IndexError, KeyError, OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as exc:
        sys.exit(f"Keyboard capture verification failed: {exc}")
