import { sign } from 'node:crypto';
const { ASC_ISSUER_ID: iss, ASC_KEY_ID: kid, ASC_PRIVATE_KEY: key } = process.env;
const apiRoot = 'https://api.appstoreconnect.apple.com/v1/';
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
const iat = Math.floor(Date.now() / 1000);
const header = encode({ alg: 'ES256', typ: 'JWT', kid });
const payload = encode({ iss, iat, exp: iat + 480, aud: 'appstoreconnect-v1' });
const input = header + '.' + payload;
const signature = sign('sha256', Buffer.from(input), { key, dsaEncoding: 'ieee-p1363' });
const jwt = input + '.' + signature.toString('base64url');
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { X509Certificate } from 'node:crypto';

const configure = process.argv[2] === '--configure';
const identifier = 'com.cjaratech.nexthit';
const name = 'Next Hit App Store Apple Sign In';
const unpack = bytes => process.platform === 'darwin'
  ? execFileSync('security',['cms','-D'],{input:bytes,stdio:['pipe','pipe','pipe']})
  : execFileSync('openssl',['smime','-inform','der','-verify','-noverify'],{input:bytes,stdio:['pipe','pipe','pipe']});
const decode = bytes => JSON.parse(execFileSync('python3', ['-c', `
import plistlib,json,sys,base64
p=plistlib.loads(sys.stdin.buffer.read())
print(json.dumps(dict(app=p['Entitlements']['application-identifier'],
  apple='Default' in p['Entitlements'].get('com.apple.developer.applesignin',[]),
  certificates=[base64.b64encode(c).decode() for c in p['DeveloperCertificates']])))
`], { input: unpack(bytes) }));
const old = decode(Buffer.from(process.env.IOS_PROVISIONING_PROFILE_BASE64,'base64'));
if (!old.app.endsWith('.'+identifier) || old.certificates.length !== 1) throw Error('Check original Next Hit profile');
const cert = new X509Certificate(Buffer.from(old.certificates[0],'base64'));
async function request(path, data) {
  const res = await fetch(apiRoot + path, {
    method: data ? 'POST' : 'GET', redirect:'error',
    headers:{Authorization:'Bearer '+jwt,'Content-Type':'application/json'},
    body:data ? JSON.stringify({data}) : undefined
  });
  const body = await res.json();
  if (!res.ok) throw Error('Apple '+path.split('?')[0]+' '+res.status+' '+body.errors?.[0]?.code);
  return body.data;
}
const apps = await request('bundleIds?filter[identifier]='+identifier);
const app = apps.find(item => item.attributes.identifier === identifier);
if (!app) throw Error('Missing Next Hit App ID');
const bundleId = {data:{type:'bundleIds',id:app.id}};
const caps = () => request('bundleIds/'+app.id+'/bundleIdCapabilities');
const hasApple = list => list.some(c=>c.attributes.capabilityType==='APPLE_ID_AUTH');
const query = 'profiles?filter[name]='+encodeURIComponent(name)+'&filter[profileState]=ACTIVE';
let profile = (await request(query)).find(p=>p.attributes.name===name);
if (configure && !profile) {
  const certs = await request('certificates?filter[serialNumber]='+cert.serialNumber);
  const match = certs.find(c=>c.attributes.certificateContent===old.certificates[0]);
  if (!match) throw Error('No matching active distribution certificate');
  console.log('Verified Next Hit distribution certificate');
  if (!hasApple(await caps())) {
    await request('bundleIdCapabilities',{type:'bundleIdCapabilities',attributes:{
      capabilityType:'APPLE_ID_AUTH',settings:[{key:'APPLE_ID_AUTH_APP_CONSENT',options:[{key:'PRIMARY_APP_CONSENT',enabled:true}]}]
    },relationships:{bundleId}});
  }
  if (!hasApple(await caps())) throw Error('Apple has not confirmed capability');
  console.log('Apple sign-in enabled');
  profile = await request('profiles',{type:'profiles',attributes:{name,profileType:'IOS_APP_STORE'},
    relationships:{bundleId,certificates:{data:[{type:'certificates',id:match.id}]}}});
}
if (!profile || profile.attributes.profileType!=='IOS_APP_STORE') throw Error('Missing Apple sign-in distribution profile');
const bytes = Buffer.from(profile.attributes.profileContent,'base64');
const current = decode(bytes);
if (!current.apple || current.app!==old.app || !current.certificates.includes(old.certificates[0])) throw Error('Invalid Apple sign-in profile');
console.log('Verified Apple sign-in distribution profile');
if (!configure) writeFileSync(process.argv[2], bytes, {mode:0o600});
