#!/usr/bin/env python3
"""Validate an iOS archive or final IPA against the release source. Never uploads."""
import argparse
import filecmp
import json
import plistlib
import stat
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZipFile

from import_atlas import REV

APP_NAME = "SentenceIsle.app"
BUNDLE_ID = "com.tobyjow.app.sentenceisle"
SOURCE = Path(__file__).resolve().parents[1] / "Content"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_identity(info, version, build):
    require(info.get("CFBundleIdentifier") == BUNDLE_ID, "unexpected bundle ID")
    actual = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    require(actual == (version, build),
            f"expected version {version} build {build}, got version {actual[0]} build {actual[1]}")


def check_ipa(path, version, build):
    with ZipFile(path) as archive:
        names = set()
        for entry in archive.infolist():
            name = PurePosixPath(entry.filename)
            require(not name.is_absolute() and ".." not in name.parts and "\\" not in entry.filename
                    and not stat.S_ISLNK(entry.external_attr >> 16) and name not in names,
                    "unsafe or duplicate path in IPA")
            names.add(name)
        apps = {name.parts[1] for name in names if len(name.parts) > 1
                and name.parts[0] == "Payload" and name.parts[1].endswith(".app")}
        require(apps == {APP_NAME}, "expected a single application in IPA Payload")
        info = plistlib.loads(archive.read(f"Payload/{APP_NAME}/Info.plist"))
        check_identity(info, version, build)


def check_app(app, version, build, distribution):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    check_identity(info, version, build)
    require({1, 2} == set(info.get("UIDeviceFamily", [])), "expected iPhone and iPad support")
    require(info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconFiles"),
            "iPhone AppIcon missing")
    require(info.get("CFBundleIcons~ipad", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconFiles"),
            "iPad AppIcon missing")
    privacy = plistlib.loads((app / "PrivacyInfo.xcprivacy").read_bytes())
    require(privacy.get("NSPrivacyTracking") is False, "privacy manifest must opt out of tracking")
    require(any(entry.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategoryUserDefaults"
                and "CA92.1" in entry.get("NSPrivacyAccessedAPITypeReasons", [])
                for entry in privacy.get("NSPrivacyAccessedAPITypes", [])),
            "missing app-local UserDefaults reason")
    require(filecmp.cmp(app / "Swift-FSRS-LICENSE.txt", SOURCE.parent / "App/Swift-FSRS-LICENSE.txt",
                        shallow=False), "FSRS notice differs from release source")
    content = app / "Content"
    source_bytes = (SOURCE / "deck.json").read_bytes()
    source_deck = json.loads(source_bytes)
    deck_bytes = (content / "deck.json").read_bytes()
    deck = json.loads(deck_bytes)
    require(deck.get("track") == source_deck["track"] == "word-atlas", "expected the full Word Atlas track")
    require(deck.get("revision") == source_deck["revision"] == REV, "Word Atlas source revision mismatch")
    require(deck_bytes == source_bytes, "bundled deck differs from release source")
    require(filecmp.cmp(content / "WORD_ATLAS_LICENSE.md", SOURCE / "WORD_ATLAS_LICENSE.md", shallow=False),
            "Word Atlas license differs from release source")
    cards = [card for group in deck["groups"] for card in group["cards"]]
    require(len(cards) == 7298, "full Word Atlas deck is missing cards")
    require(len({card["topic"] for card in cards}) == 19 and len({card["level"] for card in cards}) == 6,
            "Word Atlas topic/CEFR coverage incomplete")
    require(len({card["focus"].strip().casefold() for card in cards}) == len(cards), "duplicate focus terms")
    require(all(card.get("topic") and card.get("level") in {"A1", "A2", "B1", "B2", "C1", "C2"}
                for card in cards), "Word Atlas topic/CEFR metadata missing")
    require(len(cards) == len({card["id"] for card in cards}), "duplicate card IDs")
    expected = {f"{card['key']}.{suffix}" for card in cards for suffix in ("mp3", "webp")}
    media_files = {file.name for file in (content / "Media").iterdir() if file.is_file()}
    require(media_files == expected, "bundled media doesn't exactly match deck")
    for name in sorted(expected):
        media = content / "Media" / name
        require(media.stat().st_size > 0, f"empty media: {name}")
        require(filecmp.cmp(media, SOURCE / "Media" / name, shallow=False),
                f"bundled media differs from release source: {name}")

    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    signed = plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", "-", "--xml", str(app)], stderr=subprocess.PIPE))
    require(not info.get("DegreeCloudContainer") and not signed.get("com.apple.developer.icloud-container-identifiers")
            and not signed.get("com.apple.developer.icloud-services"), "offline release must not enable CloudKit")
    if distribution:
        raw = subprocess.check_output(["security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")])
        profile = plistlib.loads(raw)
        entitlements = profile["Entitlements"]
        team = signed.get("com.apple.developer.team-identifier")
        require(entitlements.get("get-task-allow") is False and not signed.get("get-task-allow")
                and not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices")
                and team and team == entitlements.get("com.apple.developer.team-identifier")
                and signed.get("application-identifier") == entitlements.get("application-identifier")
                and signed["application-identifier"].split(".", 1)[-1] == BUNDLE_ID,
                "not signed with a matching App Store distribution profile")
        require(profile["ExpirationDate"].replace(tzinfo=timezone.utc) > datetime.now(timezone.utc),
                "App Store distribution profile expired")
        with TemporaryDirectory(prefix="degree-cert-") as staging:
            prefix = Path(staging) / "leaf"
            subprocess.run(["codesign", "-d", f"--extract-certificates={prefix}", str(app)],
                           check=True, stderr=subprocess.PIPE)
            require(prefix.with_name("leaf0").read_bytes() in profile["DeveloperCertificates"],
                    "signing certificate is absent from the App Store profile")
    print(f"Verified {version} ({build}), {len(cards)} cards with matching media, "
          "iPhone/iPad icons, privacy manifest, licenses and offline signature.")
    print("App Store profile verified locally; no upload or server validation performed." if distribution
          else "Archive check only; App Store export is not verified.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path, help=".xcarchive or exported .ipa")
    parser.add_argument("--version", default="1.0.0", help="expected marketing version (default: 1.0.0)")
    parser.add_argument("--build", required=True, help="expected CFBundleVersion")
    parser.add_argument("--distribution", action="store_true",
                        help="require an App Store distribution profile (always required for an IPA)")
    args = parser.parse_args()
    path = args.artifact.resolve()

    if path.suffix == ".ipa":
        check_ipa(path, args.version, args.build)
        with TemporaryDirectory(prefix="degree-ipa-") as staging:
            subprocess.run(["ditto", "-x", "-k", str(path), staging], check=True)
            check_app(Path(staging) / "Payload" / APP_NAME, args.version, args.build, distribution=True)
    else:
        require(path.suffix == ".xcarchive", "expected an .xcarchive or .ipa")
        check_app(path / "Products" / "Applications" / APP_NAME,
                  args.version, args.build, distribution=args.distribution)


if __name__ == "__main__":
    try:
        main()
    except (BadZipFile, OSError, ValueError, KeyError, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"FAIL: {error}")
