// Publishes the owner proof next to the agent cards and pins its hash on chain:
// the Guardian agent's registry record gets metadata "ownerProof" = "<url>#sha256=<hex>".
// Anyone can fetch the record, hash it and compare with the chain. No personal data:
// only the two statements, the credential id (public on chain) and the verifier's result.
import { writeFileSync, mkdirSync } from 'node:fs';
import path from 'node:path';
import { CARDS_DIR, CARD_BASE_URL, explorerTx } from '../src/config.js';
import { loadAccount } from '../src/chain.js';
import { mcp, type BuildPayload } from '../src/mcp.js';
import { submitBuild } from '../src/chain.js';
import { loadState, sha256Hex, publishCards, cardUrl } from '../src/registry.js';
import { currentProof, saveOnChain } from '../src/owner-proof.js';
import { record } from '../src/audit.js';

const FILE = 'guardian-owner-proof.json';
const proof = currentProof();
if (!proof?.verified) throw new Error('no verified owner proof yet: open /owner/prove first');

const guardian = loadState()['guardian-agent.json'];
if (!guardian?.tokenId || guardian.owner !== proof.owner) throw new Error('owner proof does not match the registered Guardian agent');

const detail: any = proof.detail ?? {};
const publicRecord = {
  type: 'GuardianOwnerProof/v1',
  network: 'Concordium testnet',
  agent: { badge: proof.badge, tokenId: guardian.tokenId, registry: '<12802,0>' },
  owner: proof.owner,
  statements: proof.statements,
  verifier: 'https://web3id-verifier.testnet.concordium.com/v0/verify',
  verifierResult: {
    challenge: detail.challenge,
    block: detail.block,
    blockTime: detail.blockTime,
    credentialStatements: detail.credentialStatements,
  },
  verifiedAt: proof.verifiedAt,
};
const bytes = JSON.stringify(publicRecord, null, 2) + '\n';
mkdirSync(CARDS_DIR, { recursive: true });
writeFileSync(path.join(CARDS_DIR, FILE), bytes);
const hash = sha256Hex(bytes);
const url = cardUrl(CARD_BASE_URL, FILE);
const value = `${url}#sha256=${hash}`;

publishCards('Publish the Guardian owner proof record');

const owner = loadAccount('owner');
const build = await mcp<BuildPayload>('build_set_metadata', {
  token_id: guardian.tokenId,
  key: 'ownerProof',
  value_hex: Buffer.from(value, 'utf8').toString('hex'),
  sender: owner.address.address,
});
const tx = await submitBuild(build, owner);
saveOnChain({ key: 'ownerProof', value, sha256: hash, recordUrl: url, tx, txUrl: explorerTx(tx) });
record(proof.badge, 'owner_proof_pinned', { key: 'ownerProof', sha256: hash, recordUrl: url, tx });
console.log({ recordUrl: url, sha256: hash, tx, txUrl: explorerTx(tx) });
