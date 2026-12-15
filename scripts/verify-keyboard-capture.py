#!/usr/bin/env python3
"""Check the packaged keyboard against the release controller's capture policy."""
import argparse
import plistlib
import re
import subprocess
import sys
from pathlib import Path

MACH_MAGICS = {
    bytes.fromhex(value)
    for value in ("feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca")
}
CAPTURE_MARKERS = (b"getUserMedia", b"KeyboardWebAudioCapture", b"WKWebView", b"KeyboardParakeet")


def inspect_binary(path):
    # Ask Apple's parser about all slices, including weak framework dependencies.
    result = subprocess.run(
        ["xcrun", "otool", "-arch", "all", "-L", str(path)], capture_output=True, text=True, check=True
    )
    header = re.compile(re.escape(str(path)) + r"(?: \(architecture [^()]+\))?:")
    lines = result.stdout.splitlines()
    if result.stderr.strip() or not lines or not header.fullmatch(lines[0]):
        raise ValueError(f"Cannot inspect Mach-O dependencies of {path.name}")
    dependencies = set()
    for line in lines[1:]:
        if header.fullmatch(line):
            continue
        if not line[:1].isspace() or "(compatibility version " not in line:
            raise ValueError(f"Unexpected Mach-O dependency output for {path.name}")
        dependencies.add(line.strip().split(" (compatibility version ", 1)[0])
    return dependencies


def verify(bundle, *, expect_web=False):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if expect_web and (info.get("SpeakReleaseTrain") != "alpha"
                       or info.get("CFBundleIdentifier") != "com.justspeaktoit.ios.alpha.keyboard"):
        raise ValueError("Web capture requires the Alpha keyboard identity")
    name = info["CFBundleExecutable"]
    if not isinstance(name, str) or not name or Path(name).name != name:
        raise ValueError("Invalid keyboard executable name")
    executable = bundle / name
    binary = executable.read_bytes()
    if binary[:4] not in MACH_MAGICS:
        raise ValueError("Keyboard executable is not Mach-O")
    # Xcode can place the unsigned Debug build's code in a dylib referenced
    # by the executable stub. A loose resource must never satisfy the check.
    dependencies = inspect_binary(executable)
    debug = bundle / f"{name}.debug.dylib"
    code = debug if f"@rpath/{debug.name}" in dependencies else executable
    verified_web = False

    for path in bundle.rglob("*"):
        if not path.is_file():
            continue
        data = binary if path == executable else path.read_bytes()
        links = dependencies if path == executable else inspect_binary(path) if data[:4] in MACH_MAGICS else ()
        links_webkit = any("/WebKit.framework/" in link for link in links)
        markers = [marker for marker in CAPTURE_MARKERS
                   if marker in data or marker.decode("ascii").encode("utf-16-le") in data]
        if expect_web and path == code:
            if not links_webkit:
                raise ValueError(f"{path.name} does not link WebKit")
            for marker in CAPTURE_MARKERS:
                if marker not in markers:
                    raise ValueError(f"{path.name} missing {marker.decode('ascii')}")
            verified_web = True
            continue
        # Reject capture in all other payloads, including scripts and frameworks.
        if links_webkit:
            raise ValueError(f"{path.name} links WebKit")
        if markers:
            raise ValueError(f"{path.relative_to(bundle)} contains {markers[0].decode('ascii')}")
    if expect_web and not verified_web:
        raise ValueError("Missing owner keyboard capture executable")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--expect-web", choices=("0", "1"), default="0")
    args = parser.parse_args()
    try:
        verify(args.bundle, expect_web=args.expect_web == "1")
    except (KeyError, OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as exc:
        sys.exit(f"Keyboard capture verification failed: {exc}")
