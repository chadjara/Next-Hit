#!/usr/bin/env bash
set -euo pipefail
umask 077

for name in IOS_CERTIFICATE_BASE64 IOS_CERTIFICATE_PASSWORD IOS_PROVISIONING_PROFILE_BASE64 NEXT_HIT_API_ORIGIN; do
  if [[ -z "${!name:-}" ]]; then
    printf 'Missing GitHub Actions setting: %s\n' "$name" >&2
    exit 1
  fi
done

python3 - "$NEXT_HIT_API_ORIGIN" <<'PY'
from urllib.parse import urlsplit
import sys

url = urlsplit(sys.argv[1])
if (url.scheme != 'https' or not url.hostname or url.hostname == 'localhost'
        or url.hostname.endswith('.localhost') or url.username or url.password
        or url.path not in ('', '/') or url.query or url.fragment):
    sys.exit('NEXT_HIT_API_ORIGIN must be a reachable HTTPS origin with no path.')
PY

bundle_id=com.cjaratech.nexthit
work_dir=$(mktemp -d "${RUNNER_TEMP}/next-hit.XXXXXX")
keychain="$work_dir/signing.keychain-db"
profile_path=
cleanup() {
  security delete-keychain "$keychain" 2>/dev/null || true
  if [[ -n "$profile_path" ]]; then rm -f "$profile_path"; fi
  rm -rf "$work_dir"
}
trap cleanup EXIT

python3 - "$work_dir" <<'PYCODE'
import base64
import binascii
import os
import sys
from pathlib import Path

folder = Path(sys.argv[1])
for name, filename in (
    ("IOS_CERTIFICATE_BASE64", "distribution.p12"),
    ("IOS_PROVISIONING_PROFILE_BASE64", "app.mobileprovision"),
):
    try:
        data = base64.b64decode("".join(os.environ[name].split()), validate=True)
    except (ValueError, binascii.Error):
        sys.exit(f"{name} is not valid Base64. Re-copy the encoded file into the GitHub secret.")
    if not data or data[0] != 0x30:
        sys.exit(f"{name} does not decode to a certificate bundle or provisioning profile.")
    (folder / filename).write_bytes(data)
PYCODE
security cms -D -i "$work_dir/app.mobileprovision" > "$work_dir/profile.plist"
plist=/usr/libexec/PlistBuddy
team_id=$("$plist" -c 'Print :TeamIdentifier:0' "$work_dir/profile.plist")
profile_uuid=$("$plist" -c 'Print :UUID' "$work_dir/profile.plist")
app_id=$("$plist" -c 'Print :Entitlements:application-identifier' "$work_dir/profile.plist")
if [[ "$app_id" != "$team_id.$bundle_id" ]]; then
  echo "The provisioning profile does not match the Next Hit app and Apple team." >&2
  exit 1
fi

profile_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profile_dir"
profile_path="$profile_dir/$profile_uuid.mobileprovision"
cp "$work_dir/app.mobileprovision" "$profile_path"

keychain_password=$(openssl rand -hex 24)
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$work_dir/distribution.p12" -k "$keychain" -P "$IOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain"

account_settings=("NEXT_HIT_APPLE=NO")
if [[ "${NEXT_HIT_APPLE:-NO}" == YES ]] && "$plist" -c 'Print :Entitlements:com.apple.developer.applesignin:0' "$work_dir/profile.plist" 2>/dev/null | grep -qx Default; then
  account_settings=("NEXT_HIT_APPLE=YES" "CODE_SIGN_ENTITLEMENTS=NextHit/Apple.entitlements")
fi
xcodebuild -version
xcodebuild archive "${account_settings[@]}" -project ios/NextHit.xcodeproj -scheme NextHit -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work_dir/NextHit.xcarchive" \
  "NEXT_HIT_API_ORIGIN=${NEXT_HIT_API_ORIGIN%/}" "CURRENT_PROJECT_VERSION=$BUILD_NUMBER" \
  CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Apple Distribution" \
  "DEVELOPMENT_TEAM=$team_id" "PROVISIONING_PROFILE_SPECIFIER=$profile_uuid"

python3 - "$work_dir/ExportOptions.plist" "$team_id" "$bundle_id" "$profile_uuid" <<'PY'
import plistlib
import sys

path, team, bundle, profile = sys.argv[1:]
with open(path, 'wb') as file:
    plistlib.dump({
        'method': 'app-store-connect',
        'destination': 'export',
        'signingStyle': 'manual',
        'signingCertificate': 'Apple Distribution',
        'teamID': team,
        'provisioningProfiles': {bundle: profile},
        'manageAppVersionAndBuildNumber': False,
    }, file)
PY

xcodebuild -exportArchive -archivePath "$work_dir/NextHit.xcarchive" \
  -exportPath "$work_dir/export" -exportOptionsPlist "$work_dir/ExportOptions.plist"

# Verify the locally exported distribution package, not a simulator or ad-hoc build.
shopt -s nullglob
ipas=("$work_dir/export/"*.ipa)
[[ ${#ipas[@]} -eq 1 ]] || { echo "Expected exactly one IPA"; exit 1; }
ipa="${ipas[0]}"
echo "SHA-256 of locally exported IPA:"
shasum -a 256 "$ipa" | awk '{ print $1 }'
mkdir "$work_dir/unpacked"
ditto -x -k "$ipa" "$work_dir/unpacked"
apps=("$work_dir/unpacked/Payload/"*.app)
[[ ${#apps[@]} -eq 1 ]] || { echo "Expected exactly one exported app"; exit 1; }
app="${apps[0]}"
codesign --verify --deep --strict --verbose=2 "$app"
codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$team_id\"" "$app"
codesign -d --verbose=4 "$app" 2>"$work_dir/signature.txt"
grep -q '^Authority=Apple Distribution:' "$work_dir/signature.txt"
codesign -d --entitlements :- "$app" > "$work_dir/signed-entitlements.plist" 2>/dev/null
security cms -D -i "$app/embedded.mobileprovision" > "$work_dir/export-profile.plist"
python3 - "$app" "$work_dir/signed-entitlements.plist" "$work_dir/export-profile.plist" "$team_id" "$bundle_id" <<'PYVERIFY'
import sys, plistlib, pathlib, datetime
app, entitlements_file, profile_file, team, bundle = sys.argv[1:]
def load(path):
    with open(path, 'rb') as f:
        return plistlib.load(f)
info=load(pathlib.Path(app)/"Info.plist")
ent=load(entitlements_file)
profile=load(profile_file)
assert info.get("CFBundleIdentifier")==bundle
assert ent.get("application-identifier")==f"{team}.{bundle}"
assert ent.get("com.apple.developer.team-identifier")==team
assert ent.get("get-task-allow", False) is False
assert profile.get("TeamIdentifier")==[team]
assert profile["Entitlements"].get("get-task-allow",False) is False
assert profile["Entitlements"].get("application-identifier")==f"{team}.{bundle}"
expiry=profile["ExpirationDate"]
assert expiry.replace(tzinfo=datetime.timezone.utc)>datetime.datetime.now(datetime.timezone.utc)
exe=pathlib.Path(app)/info["CFBundleExecutable"]
assert exe.is_file()
print("Distribution identity, bundle ID, entitlement and provisioning-profile checks passed")
print("Version:",info["CFBundleShortVersionString"],"build:",info["CFBundleVersion"])
print("Signed entitlement keys:",", ".join(sorted(ent)))
PYVERIFY
while IFS= read -r -d '' item; do
  if file -b "$item" | grep -q 'Mach-O'; then
    codesign --verify --strict --verbose=2 "$item"
  fi
done < <(find "$app" -type f -print0)
echo "SIGNED_BINARY_VERIFICATION=PASS (local export only; no upload)"
