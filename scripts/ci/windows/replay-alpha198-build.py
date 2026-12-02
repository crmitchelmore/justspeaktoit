"""Isolated validation only. Replay one historical error, then build and test on real Windows."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch


def main():
    if sys.platform != "win32" or os.environ.get("GITHUB_REF") != "refs/heads/verify/alpha198-native-x64-recovery":
        raise RuntimeError("This replay requires the isolated Windows validation branch")
    scratch = Path.cwd() / ".build"
    if os.path.lexists(scratch):
        raise RuntimeError("Replay requires a clean workspace")
    folder = Path(__file__).resolve().parent
    recorded_error = (folder / "alpha198-map-error.txt").read_text().strip()
    partial = scratch / "x86_64-unknown-windows-msvc" / "release" / "SpeakAutomationKit.build"

    spec = importlib.util.spec_from_file_location("native", folder / "build-native.py")
    native = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(native)
    # Anchor the replay to the exact path and byte contents of the captured diagnostic.
    if not native.is_output_map_error(recorded_error.encode(), partial / "output-file-map.json"):
        raise RuntimeError("The captured diagnostic does not refer to this runner's actual checkout")

    real_popen = subprocess.Popen
    first_call = True

    def popen(args, *other, **options):
        nonlocal first_call
        if first_call:
            if args != native.BUILD:
                raise RuntimeError("Unexpected first executable in native build")
            first_call = False
            partial.mkdir(parents=True)
            print("TEST REPLAY: substituting only the initial compiler exit with the recorded Alpha 198 diagnostic", flush=True)
            args = [sys.executable, "-c", "import sys; print(sys.argv[1]); sys.exit(1)", recorded_error]
        return real_popen(args, *other, **options)

    with patch.object(subprocess, "Popen", popen):
        result = native.main()
    if result:
        return result
    assignments = Path(os.environ["GITHUB_ENV"]).read_text(encoding="utf-8").splitlines()
    target = Path(next(line.removeprefix("SWIFTPM_BUILD_DIR=") for line in assignments
                       if line.startswith("SWIFTPM_BUILD_DIR="))).resolve(strict=True)
    if (first_call or target.drive.lower() == scratch.drive.lower()
            or not target.is_relative_to(Path(tempfile.gettempdir()).resolve())
            or scratch.resolve(strict=True) != scratch):
        raise RuntimeError("Expected a real workspace directory and a separate SwiftPM build on the alternate drive")
    print(f"REPLAY VERIFIED: workspace {scratch}, SwiftPM build {target}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
