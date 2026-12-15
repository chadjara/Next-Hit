#!/usr/bin/env bash
set -euo pipefail
umask 077

for name in IOS_CERTIFICATE_BASE64 IOS_CERTIFICATE_PASSWORD IOS_PROVISIONING_PROFILE_BASE64 ASC_PRIVATE_KEY ASC_KEY_ID ASC_ISSUER_ID NEXT_HIT_API_ORIGIN; do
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
curl --fail --silent --show-error --max-time 20 "$NEXT_HIT_API_ORIGIN/" > /dev/null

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
printf '%s\n' "$ASC_PRIVATE_KEY" > "$work_dir/AuthKey_$ASC_KEY_ID.p8"
if [[ "${NEXT_HIT_APPLE:-NO}" == YES ]]; then
  node ios/account-profile.mjs "$work_dir/app.mobileprovision"
fi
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
        'destination': 'upload',
        'signingStyle': 'manual',
        'signingCertificate': 'Apple Distribution',
        'teamID': team,
        'provisioningProfiles': {bundle: profile},
        'manageAppVersionAndBuildNumber': False,
        'testFlightInternalTestingOnly': True,
    }, file)
PY

xcodebuild -exportArchive -archivePath "$work_dir/NextHit.xcarchive" \
  -exportPath "$work_dir/export" -exportOptionsPlist "$work_dir/ExportOptions.plist" \
  -authenticationKeyPath "$work_dir/AuthKey_$ASC_KEY_ID.p8" \
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
