#!/usr/bin/env python3
"""CloudKit signing for the direct-download (Developer ID) Mac app.

History, Compare Models and API-key sync need the train's iCloud container
entitlement. Developer ID apps may only carry it with an embedded Developer ID
provisioning profile that lists the container; without one the app is killed
at launch, and without the entitlement sync silently disables itself (the
cause of Alpha Mac and iPhone History never meeting).

  entitlements BASE PROFILE CONTAINER OUTPUT
      Writes BASE plus the CloudKit entitlements PROFILE allows for CONTAINER.
  verify APP CONTAINER
      Fails unless APP is signed for CONTAINER in Production CloudKit and embeds
      a matching, unexpired Developer ID profile.
"""
import datetime
import plistlib
import subprocess
import sys
from pathlib import Path

CONTAINERS = "com.apple.developer.icloud-container-identifiers"
SERVICES = "com.apple.developer.icloud-services"
ENVIRONMENT = "com.apple.developer.icloud-container-environment"
APP_ID = "com.apple.application-identifier"
TEAM_ID = "com.apple.developer.team-identifier"
PRODUCTION = "Production"
# A shipped Developer ID app stops launching when its profile expires.
MINIMUM_PROFILE_LIFETIME = datetime.timedelta(days=365)


class SigningError(Exception):
    pass


def profile_plist(data: bytes) -> dict:
    """The property list inside a CMS-signed profile, without verifying the signature."""
    start, end = data.find(b"<?xml"), data.find(b"</plist>")
    if start < 0 or end < 0:
        raise SigningError("provisioning profile has no embedded property list")
    return plistlib.loads(data[start:end + len(b"</plist>")])


def as_list(value) -> list:
    if value is None:
        return []
    return list(value) if isinstance(value, (list, tuple)) else [value]


def profile_allows(profile: dict, container: str) -> dict:
    entitlements = profile.get("Entitlements") or {}
    problems = []
    if container not in as_list(entitlements.get(CONTAINERS)):
        problems.append(f"{CONTAINERS} lacks {container}")
    services = as_list(entitlements.get(SERVICES))
    if "*" not in services and "CloudKit" not in services:
        problems.append(f"{SERVICES} lacks CloudKit")
    environments = as_list(entitlements.get(ENVIRONMENT))
    if environments and PRODUCTION not in environments:
        problems.append(f"{ENVIRONMENT} lacks {PRODUCTION}")
    if not entitlements.get(APP_ID):
        problems.append(f"no {APP_ID}")
    if problems:
        raise SigningError("Developer ID profile " + "; ".join(problems))
    return entitlements


def cloudkit_entitlements(base: dict, profile: dict, container: str) -> dict:
    allowed = profile_allows(profile, container)
    result = dict(base)
    result.update({
        APP_ID: allowed[APP_ID],
        CONTAINERS: [container],
        SERVICES: ["CloudKit"],
        # Developer ID apps must use Production: it is where TestFlight and
        # App Store iPhone builds read and write.
        ENVIRONMENT: PRODUCTION,
    })
    if allowed.get(TEAM_ID):
        result[TEAM_ID] = allowed[TEAM_ID]
    return result


def check_signed(entitlements: dict, profile: dict, bundle_id: str, container: str,
                 now: datetime.datetime) -> list:
    problems = []
    if container not in as_list(entitlements.get(CONTAINERS)):
        problems.append(f"signed {CONTAINERS} lacks {container} (History sync would be disabled)")
    if "CloudKit" not in as_list(entitlements.get(SERVICES)):
        problems.append(f"signed {SERVICES} lacks CloudKit")
    if entitlements.get(ENVIRONMENT) != PRODUCTION:
        problems.append(f"signed {ENVIRONMENT} is {entitlements.get(ENVIRONMENT)!r}, not {PRODUCTION!r}")
    app_id = entitlements.get(APP_ID, "")
    if not app_id.endswith("." + bundle_id):
        problems.append(f"signed {APP_ID} {app_id!r} does not match {bundle_id}")
    if profile is None:
        problems.append("no Contents/embedded.provisionprofile (the app would be killed at launch)")
        return problems
    try:
        allowed = profile_allows(profile, container)
    except SigningError as error:
        problems.append(str(error))
        return problems
    if allowed.get(APP_ID) != app_id:
        problems.append(f"embedded profile is for {allowed.get(APP_ID)!r}, not {app_id!r}")
    expires = profile.get("ExpirationDate")
    if not isinstance(expires, datetime.datetime):
        problems.append("embedded profile has no ExpirationDate")
    else:
        if expires.tzinfo is None:
            expires = expires.replace(tzinfo=datetime.timezone.utc)
        if expires - now < MINIMUM_PROFILE_LIFETIME:
            problems.append(f"embedded profile expires {expires:%Y-%m-%d}; regenerate it")
    return problems


def signed_entitlements(app: Path) -> dict:
    output = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(app)],
                            check=True, capture_output=True).stdout
    return plistlib.loads(output) if output.strip() else {}


def verify(app: Path, container: str) -> int:
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    profile_path = app / "Contents/embedded.provisionprofile"
    profile = profile_plist(profile_path.read_bytes()) if profile_path.exists() else None
    now = datetime.datetime.now(datetime.timezone.utc)
    problems = check_signed(signed_entitlements(app), profile, info["CFBundleIdentifier"], container, now)
    if problems:
        for problem in problems:
            print(f"::error::{app.name}: {problem}")
        return 1
    print(f"{app.name} is signed for CloudKit container {container} (Production) with a matching Developer ID profile")
    return 0


def main(argv: list) -> int:
    try:
        if len(argv) == 5 and argv[0] == "entitlements":
            base, profile, container, output = argv[1:]
            entitlements = cloudkit_entitlements(plistlib.loads(Path(base).read_bytes()),
                                                 profile_plist(Path(profile).read_bytes()), container)
            Path(output).parent.mkdir(parents=True, exist_ok=True)
            Path(output).write_bytes(plistlib.dumps(entitlements))
            return 0
        if len(argv) == 3 and argv[0] == "verify":
            return verify(Path(argv[1]), argv[2])
    except SigningError as error:
        print(f"::error::{error}. In the Apple Developer portal, enable iCloud (CloudKit) on the Mac App ID "
              "and tick the train's container, then rerun.")
        return 1
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
