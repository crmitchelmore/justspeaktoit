"""Build SpeakWindows. On the known SwiftPM write error, try a clean job-local volume."""

import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile


BUILD = ["swift", "build", "--configuration", "release", "--product", "SpeakWindows", "--jobs", "4"]


def is_output_map_error(line, expected):
    if not line.startswith(b"error: Error Domain=NSCocoaErrorDomain Code=512 "):
        return False
    fields = line.partition(b"UserInfo={")[2].rstrip()
    if not fields.endswith(b"}"):
        return False
    # NSError can list its fields in either order. Match whole fields, including their names.
    entries = re.split(rb",\s+(?=[A-Za-z_][A-Za-z_0-9]*=)", fields[:-1])
    return (b"NSUnderlyingError=Win32Error(code: 50)" in entries
            and b"NSFilePath=" + os.fsencode(expected) in entries)


def valid_output_map(path):
    try:
        with path.open("rb") as source:
            mapping = json.load(source)
    except (OSError, ValueError):
        return False
    return (isinstance(mapping, dict) and bool(mapping)
            and all(isinstance(outputs, dict) for outputs in mapping.values())
            and any(name and outputs for name, outputs in mapping.items()))


def main():
    workspace = Path.cwd()
    scratch = workspace / ".build"
    expected = scratch / "x86_64-unknown-windows-msvc" / "release" / "SpeakAutomationKit.build" / "output-file-map.json"
    fresh = not os.path.lexists(scratch)
    output_map_error = False
    with subprocess.Popen(BUILD, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as proc:
        for line in proc.stdout:
            sys.stdout.buffer.write(line)
            sys.stdout.buffer.flush()
            if is_output_map_error(line, expected):
                output_map_error = True
    if proc.returncode == 0 or not (fresh and output_map_error and sys.platform == "win32"):
        return proc.returncode

    temp = Path(tempfile.gettempdir()).resolve()
    if not scratch.is_dir() or scratch.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        return proc.returncode
    if workspace.drive.casefold() == temp.drive.casefold():
        return proc.returncode
    # Report the actual volume types in the runner log before trying the other drive.
    for drive in (workspace.drive, temp.drive):
        subprocess.run(["fsutil", "fsinfo", "volumeinfo", drive])

    # Exercise SwiftPM's real atomic map writer on the other drive before redirecting .build.
    with tempfile.TemporaryDirectory(prefix="jsti-plan-", dir=temp) as probe:
        result = subprocess.run([*BUILD, "--scratch-path", probe, "--print-manifest-job-graph"],
                                stdout=subprocess.DEVNULL)
        if result.returncode or not valid_output_map(Path(probe) / expected.relative_to(scratch)):
            print("Alternate SwiftPM scratch did not produce the expected output file map.", flush=True)
            return result.returncode or proc.returncode

    # Preserve the partial build from this invocation. A junction also covers tools and
    # native tests that open <working directory>/.build directly.
    alternate = Path(tempfile.mkdtemp(prefix="jsti-swiftpm-", dir=temp))
    saved = Path(tempfile.mkdtemp(prefix="jsti-failed-build-", dir=workspace))
    scratch.rename(saved / ".build")
    subprocess.run(["pwsh", "-NoProfile", "-Command",
                    "$ErrorActionPreference = 'Stop'; "
                    "New-Item -ItemType Junction -Path .build -Target $env:JSTI_BUILD_TARGET | Out-Null"],
                   env={**os.environ, "JSTI_BUILD_TARGET": str(alternate)}, check=True)
    print(f"Retrying native build with {scratch} pointing to {alternate}.", flush=True)
    if not scratch.samefile(alternate):
        raise RuntimeError("SwiftPM scratch junction did not resolve to the verified volume")
    return subprocess.run(BUILD).returncode


if __name__ == "__main__":
    sys.exit(main())
