// Only the signing step on protected main receives the private PKCS#8 key.
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { createPrivateKey, createPublicKey, createHash, sign, verify } from 'node:crypto';
import { strict as check } from 'node:assert';

const [, , mode, dir] = process.argv;
const cfg = JSON.parse(readFileSync(new URL('../brand/product.json', import.meta.url)));
const { version, channel, repository, updateKey, name, bundleID } = cfg;
check(['stable', 'beta'].includes(channel));
check.match(version, channel === 'stable' ? /^\d+\.\d+\.\d+$/ : /^\d+\.\d+\.\d+-beta\.[1-9]\d*$/);
const key = createPublicKey({key:{kty:'OKP',crv:'Ed25519',x:Buffer.from(updateKey,'base64').toString('base64url')},format:'jwk'});
// Existing beta apps authenticate the channel inside the payload. Give them a
// separately signed offer for the same stable ZIP, without weakening the client.
const channels = channel === 'stable' ? ['stable','beta'] : ['beta'];
const zip = name+'-'+version+'-arm64.zip', dmg = name+'-'+version+'-arm64.dmg';
const intelZip = name+'-'+version+'-x86_64.zip', intelDmg = name+'-'+version+'-x86_64.dmg';
const sha = f => createHash('sha256').update(readFileSync(join(dir,f))).digest('hex');
const url = f => 'https://github.com/'+repository+'/releases/download/v'+version+'/'+f;
const notesI18n = JSON.parse(readFileSync(new URL('../brand/notes.json',import.meta.url)));
const release = {
  product: bundleID, version, notes: notesI18n.en, notesI18n,
  installer:{url:url(dmg),sha256:sha(dmg)},
  intelInstaller:{url:url(intelDmg),sha256:sha(intelDmg)},
  // 1.1.0 validates exactly one entry in platforms. Sign both in one envelope.
  additionalPlatforms:{'macos-x86_64':{version,url:url(intelZip),sha256:sha(intelZip)}},
  platforms:{'macos-arm64':{version,url:url(zip),sha256:sha(zip)}}
};
if (mode === 'sign') {
  check.match(process.env.GITHUB_SHA, /^[a-f0-9]{40}$/);
  const privateKey = createPrivateKey({key:Buffer.from(process.env.SILKDESK_UPDATE_KEY,'base64'),format:'der',type:'pkcs8'});
  delete process.env.SILKDESK_UPDATE_KEY;
  for (const target of channels) {
    const payload = Buffer.from(JSON.stringify({...release,channel:target,commit:process.env.GITHUB_SHA}));
    const signature = sign(null,payload,privateKey);
    check(verify(null,payload,key,signature),'Release key does not match the product');
    writeFileSync(join(dir,target+'.json'), JSON.stringify({
      payload:payload.toString('base64'),signature:signature.toString('base64')
    })+'\n');
  }
  const files = [dmg,zip,intelDmg,intelZip,...channels.map(c=>c+'.json')];
  writeFileSync(join(dir,'SHA256SUMS'),files.map(f=>sha(f)+'  '+f+'\n').join(''));
} else check.equal(mode,'verify');

let commit = process.env.EXPECTED_COMMIT || (mode === 'sign' ? process.env.GITHUB_SHA : undefined);
for (const target of channels) {
  const envelope = JSON.parse(readFileSync(join(dir,target+'.json')));
  const bytes = Buffer.from(envelope.payload, 'base64');
  check(verify(null,bytes,key,Buffer.from(envelope.signature,'base64')), 'Signature rejected');
  const feed = JSON.parse(bytes);
  check.match(feed.commit,/^[a-f0-9]{40}$/);
  commit ??= feed.commit;
  check.deepEqual(feed, {...release,channel:target,commit});
  console.log('Authenticated '+target+' '+version+' @ '+commit+' · ZIP '+release.platforms['macos-arm64'].sha256);
}
