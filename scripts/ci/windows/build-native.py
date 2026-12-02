"""Build SpeakWindows. On the known SwiftPM write error, try a clean job-local volume."""

import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


BUILD = ["swift", "build", "--configuration", "release", "--product", "SpeakWindows", "--jobs", "4"]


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
            if (b"error: Error Domain=NSCocoaErrorDomain Code=512" in line
                    and b"Win32Error(code: 50)" in line and os.fsencode(expected) in line):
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
        if result.returncode or not (Path(probe) / expected.relative_to(scratch)).is_file():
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
