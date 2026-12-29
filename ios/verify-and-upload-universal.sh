#!/usr/bin/env bash
set -euo pipefail
umask 077

for name in IOS_CERTIFICATE_BASE64 IOS_CERTIFICATE_PASSWORD IOS_PROVISIONING_PROFILE_BASE64 NEXT_HIT_API_ORIGIN ASC_PRIVATE_KEY ASC_KEY_ID ASC_ISSUER_ID BUILD_NUMBER; do
  if [[ -z "${!name:-}" ]]; then
    printf 'Missing GitHub Actions setting: %s\n' "$name" >&2
    exit 1
  fi
done

python3 - "$NEXT_HIT_API_ORIGIN" <<'PY'
from urllib.parse import urlsplit
import sys

url = urlsplit(sys.argv[1])
if (url.scheme != 'https' or url.hostname != 'nexthit.cjaratech.com' or url.hostname == 'localhost'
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
assert sorted(info.get("UIDeviceFamily", [])) == [1, 2], "Expected universal iPhone and iPad package"
assert set(info.get("UISupportedInterfaceOrientations~ipad", [])) == {"UIInterfaceOrientationPortrait","UIInterfaceOrientationPortraitUpsideDown","UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"}, "iPad orientations missing"
print("UNIVERSAL_DEVICE_FAMILY=PASS")
assert info.get("CFBundleVersion")==__import__('os').environ['BUILD_NUMBER']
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
echo "SIGNED_BINARY_VERIFICATION=PASS (local export, verifying before upload)"
# Only send the same signed IPA to App Store Connect. Not an App Store submission.
key_dir="$HOME/.appstoreconnect/private_keys"
api_key_path="$key_dir/AuthKey_${ASC_KEY_ID}.p8"
mkdir -m 700 -p "$key_dir"
test ! -e "$api_key_path"
trap 'rm -f "$api_key_path"; cleanup' EXIT
printf '%s\n' "$ASC_PRIVATE_KEY" > "$api_key_path"
chmod 600 "$api_key_path"
# Check current build metadata before uploading; never duplicate an existing build.
node <<'JS'
const crypto=require('node:crypto');
const now=Math.floor(Date.now()/1000);
const enc=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
const msg=enc({alg:'ES256',kid:process.env.ASC_KEY_ID,typ:'JWT'})+'.'+enc({iss:process.env.ASC_ISSUER_ID,iat:now,exp:now+300,aud:'appstoreconnect-v1'});
const jwt=msg+'.'+crypto.sign('sha256',Buffer.from(msg),{key:process.env.ASC_PRIVATE_KEY.replace(/\\n/g,'\n'),dsaEncoding:'ieee-p1363'}).toString('base64url');
async function get(path,params) {
 const url=new URL('https://api.appstoreconnect.apple.com/v1/'+path);
 for(const [k,v] of Object.entries(params))url.searchParams.set(k,v);
 const r=await fetch(url,{headers:{Authorization:'Bearer '+jwt},redirect:'error',signal:AbortSignal.timeout(15000)});
 if(!r.ok)throw Error('Apple metadata HTTP '+r.status);
 const j=await r.json();if(j.links?.next)throw Error('Ambiguous paginated Apple metadata');return j;
}
(async()=>{
 const a=await get('apps',{'filter[bundleId]':'com.cjaratech.nexthit',limit:'2'});
 if(a.data.length!==1)throw Error('Next Hit App Store identity not unique');
 const b=await get('builds',{'filter[app]':a.data[0].id,'filter[version]':process.env.BUILD_NUMBER,limit:'100'});
 if(b.data.length)throw Error('This build already exists; stop instead of re-uploading');
 console.log('Apple preflight: exact Next Hit build number unused.');
})().catch(e=>{console.error(e.message);process.exit(1)});
JS
xcrun altool --upload-app --type ios --file "$ipa" --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" --output-format json
echo "TESTFLIGHT_UPLOAD_ACCEPTED"

# Read back status of the exact new build. No groups, accounts or permissions changed.
node <<'JS'
const crypto=require('node:crypto');
function token(){const now=Math.floor(Date.now()/1000),enc=x=>Buffer.from(JSON.stringify(x)).toString('base64url'),msg=enc({alg:'ES256',kid:process.env.ASC_KEY_ID,typ:'JWT'})+'.'+enc({iss:process.env.ASC_ISSUER_ID,iat:now,exp:now+300,aud:'appstoreconnect-v1'});return msg+'.'+crypto.sign('sha256',Buffer.from(msg),{key:process.env.ASC_PRIVATE_KEY.replace(/\\n/g,'\n'),dsaEncoding:'ieee-p1363'}).toString('base64url')}
async function get(path,params={}) {
 const url=new URL('https://api.appstoreconnect.apple.com/v1/'+path);
 for(const [k,v] of Object.entries(params))url.searchParams.set(k,v);
 const r=await fetch(url,{headers:{Authorization:'Bearer '+token()},redirect:'error',signal:AbortSignal.timeout(15000)});
 if(!r.ok)throw Error('Apple metadata HTTP '+r.status);
 const j=await r.json();if(j.links?.next)throw Error('Ambiguous Apple metadata');return j;
}
(async()=>{
 const a=await get('apps',{'filter[bundleId]':'com.cjaratech.nexthit',limit:'2'});if(a.data.length!==1)throw Error('Exact Next Hit not found');
 for(let i=0;i<8;i++){
   const r=await get('builds',{'filter[app]':a.data[0].id,'filter[version]':process.env.BUILD_NUMBER,include:'preReleaseVersion',limit:'100'});
   const trains=new Set((r.included||[]).filter(x=>x.type==='preReleaseVersions'&&x.attributes.version==='0.1.0'&&x.attributes.platform==='IOS').map(x=>x.id));
   const matches=r.data.filter(b=>trains.has(b.relationships?.preReleaseVersion?.data?.id));
   if(matches.length===1){
     const b=matches[0];console.log('Next Hit exact build '+process.env.BUILD_NUMBER+' processing: '+b.attributes.processingState);
     if(b.attributes.processingState==='VALID'){const d=await get('builds/'+encodeURIComponent(b.id)+'/buildBetaDetail');console.log('Internal build state: '+String(d.data?.attributes?.internalBuildState));break;}
     if(b.attributes.processingState!=='PROCESSING')break;
   }else console.log('Waiting for exact build to appear');
   if(i<7)await new Promise(r=>setTimeout(r,60000));
 }
})().catch(e=>{console.log('Upload accepted; read-only Apple processing check unavailable: '+e.message)});
JS
