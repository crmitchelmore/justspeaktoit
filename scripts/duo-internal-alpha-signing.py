"""Validate installed Alpha profiles and apply exact manual signing to Release targets."""
import datetime
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
state = root / "manual-signing.json"
config = json.loads(Path("Sources/SpeakCore/Resources/ReleaseTrains.json").read_text())["alpha"]
app = config["iosBundleIdentifier"]

if sys.argv[2] == "install":
    team = os.environ["APPLE_TEAM_ID"]
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise SystemExit("Invalid distribution team")
    paths = {
        app: "ios-appstore",
        app + ".JustSpeakToItWidgetExtension": "ios-widget-appstore",
        app + ".keyboard": "ios-keyboard-appstore",
    }
    share = (root / "ios-share-appstore.provisionprofile").is_file()
    watch = all((root / f"{name}.provisionprofile").is_file()
                for name in ("watch-appstore", "watch-widget-appstore"))
    if share:
        paths[app + ".share"] = "ios-share-appstore"
    if watch:
        paths[app + ".watchkitapp"] = "watch-appstore"
        paths[app + ".watchkitapp.widget"] = "watch-widget-appstore"

    ids = {}
    names = {}
    modern_profiles = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
    modern_profiles.mkdir(parents=True, exist_ok=True)
    for identifier, name in paths.items():
        source = root / f"{name}.provisionprofile"
        profile = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", str(source)]))
        entitlements = profile["Entitlements"]
        if (profile["TeamIdentifier"] != [team]
                or entitlements.get("application-identifier") != f"{team}.{identifier}"
                or entitlements.get("get-task-allow", False)
                or profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices")
                or profile["ExpirationDate"] <= datetime.datetime.now(datetime.UTC).replace(tzinfo=None)):
            raise SystemExit(f"Profile is unsuitable for distribution to {identifier}")
        uuid = profile["UUID"]
        if not re.fullmatch(r"[0-9a-fA-F-]{36}", uuid):
            raise SystemExit(f"Invalid profile identifier for {identifier}")
        shutil.copyfile(source, modern_profiles / f"{uuid}.mobileprovision")
        ids[identifier] = uuid
        names[identifier] = profile["Name"]

    state.write_text(json.dumps({"team": team, "names": names}))
    export = {"method": "app-store-connect", "teamID": team, "signingStyle": "manual",
              "signingCertificate": "Apple Distribution", "provisioningProfiles": ids, "uploadSymbols": True}
    (root / "signing.plist").write_bytes(plistlib.dumps(export))
    with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as output:
        print(f"BUNDLE_ID={app}", file=output)
        print(f"IOS_APP_GROUP={config['iosAppGroup']}", file=output)
        print(f"IOS_CLOUD_CONTAINER={config['iosCloudContainer']}", file=output)
        print(f"MAC_CLOUD_CONTAINER={config['cloudContainer']}", file=output)
        print(f"TUIST_IOS_SHARE_EXTENSION={int(share)}", file=output)
        print(f"TUIST_WATCH_APP={int(watch)}", file=output)
    print(f"Verified distribution profiles. Share preview {share}; Watch preview {watch}.")
else:
    metadata = json.loads(state.read_text())
    project = Path("Just Speak to It.xcodeproj/project.pbxproj")
    pattern = re.compile(
        r"(?P<prefix>[A-F0-9]{24} /\* Release \*/ = \{\n\t\t\tisa = XCBuildConfiguration;\n"
        r"\t\t\tbuildSettings = \{\n)(?P<settings>.*?)(?P<suffix>\n\t\t\t\};\n\t\t\tname = Release;)",
        re.S,
    )
    patched = set()

    def sign(match):
        settings = match["settings"]
        bundle = re.search(r'^\s*PRODUCT_BUNDLE_IDENTIFIER = "?([A-Za-z0-9.-]+)"?;', settings, re.M)
        if bundle is None or bundle[1] not in metadata["names"]:
            return match[0]
        identifier = bundle[1]
        values = {"CODE_SIGN_STYLE": "Manual", "CODE_SIGN_IDENTITY": '"Apple Distribution"',
                  "DEVELOPMENT_TEAM": metadata["team"],
                  "PROVISIONING_PROFILE_SPECIFIER": json.dumps(metadata["names"][identifier], ensure_ascii=False)}
        for key, value in values.items():
            settings = re.sub(rf"^\t{{4}}{key} = [^\n]+;\n?", "", settings, flags=re.M)
            settings += f"\n\t\t\t\t{key} = {value};"
        patched.add(identifier)
        return match["prefix"] + settings + match["suffix"]

    generated = pattern.sub(sign, project.read_text())
    if patched != metadata["names"].keys():
        raise SystemExit("Generated project is missing one or more exact Release signing targets")
    project.write_text(generated)
