// The private PKCS#8 key is only present in the signing step on protected main.
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { createPrivateKey, createPublicKey, createHash, sign, verify } from 'node:crypto';
import { strict as check } from 'node:assert';

const [, , mode, dir] = process.argv;
const cfg = JSON.parse(readFileSync(new URL('../brand/product.json', import.meta.url)));
const { version, channel, repository, updateKey, name, bundleID } = cfg;
const key = createPublicKey({key:{kty:'OKP',crv:'Ed25519',x:Buffer.from(updateKey,'base64').toString('base64url')},format:'jwk'});
const file = join(dir, channel+'.json');
const zip = name+'-'+version+'-arm64.zip', dmg = name+'-'+version+'-arm64.dmg';
const sha = f => createHash('sha256').update(readFileSync(join(dir,f))).digest('hex');
const url = f => 'https://github.com/'+repository+'/releases/download/v'+version+'/'+f;
if(mode === 'sign') {
  const privateKey = createPrivateKey({key:Buffer.from(process.env.SILKDESK_UPDATE_KEY,'base64'),format:'der',type:'pkcs8'});
  delete process.env.SILKDESK_UPDATE_KEY;
  const notes=readFileSync(new URL('../brand/notes.json',import.meta.url),'utf8');
  const payload = Buffer.from(JSON.stringify({
    product: bundleID, channel, version, commit:process.env.GITHUB_SHA,
    notes:JSON.parse(notes).en, notesI18n:JSON.parse(notes),
    installer:{url:url(dmg), sha256:sha(dmg)},
    platforms:{'macos-arm64':{version,url:url(zip),sha256:sha(zip)}}
  }));
  const signature=sign(null,payload,privateKey);
  check(verify(null,payload,key,signature),'Release key does not match the product');
  writeFileSync(file,JSON.stringify({payload:payload.toString('base64'),signature:signature.toString('base64')})+'\n');
  writeFileSync(join(dir,'SHA256SUMS'),[dmg,zip,channel+'.json'].map(f=>sha(f)+'  '+f+'\n').join(''));
} else check.equal(mode,'verify');
const envelope = JSON.parse(readFileSync(file));
const bytes = Buffer.from(envelope.payload, 'base64');
check(verify(null,bytes,key,Buffer.from(envelope.signature,'base64')), 'Signature rejected');
const feed=JSON.parse(bytes);
check.equal(feed.channel,channel);
check.equal(feed.product,bundleID);
check.equal(feed.version,version);
check.match(feed.commit,/^[a-f0-9]{40}$/);
if(process.env.EXPECTED_COMMIT) check.equal(feed.commit,process.env.EXPECTED_COMMIT);
check.deepEqual(feed.platforms,{'macos-arm64':{version,url:url(zip),sha256:sha(zip)}});
check.deepEqual(feed.installer,{url:url(dmg),sha256:sha(dmg)});
console.log('Authenticated '+version+' @ '+feed.commit+' · DMG '+sha(dmg));
