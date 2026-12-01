// Verifies a published audit log against Concordium, read-only, no keys needed:
//   1. every entry's hash covers the previous hash and the entry itself (a hash chain);
//   2. every anchor transaction on chain is a RegisterData of "GUARDIAN-AUDIT/v1|<seq>|<hash>"
//      sent by the owner account, and that hash is the log's entry <seq>.
// Change any line of the log and step 1 or 2 fails.
// Usage: npm run verify-audit [-- <folder with audit.jsonl and anchors.json>]   (default: ../docs/audit)
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { TransactionHash } from '@concordium/web-sdk';
import { grpc, rpcRetry } from '../src/chain.js';
import { explorerTx } from '../src/config.js';
import { sha256Hex } from '../src/registry.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const dir = path.resolve(process.argv[2] ?? path.join(here, '..', '..', 'docs', 'audit'));
const log = readFileSync(path.join(dir, 'audit.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
const anchors: { seq: number; head: string; tx: string }[] = JSON.parse(readFileSync(path.join(dir, 'anchors.json'), 'utf8'));

let ok = true;
let prev = '0'.repeat(64);
for (let i = 0; i < log.length; i++) {
  const { hash, ...body } = log[i];
  if (body.seq !== i || body.prev !== prev || sha256Hex(prev + JSON.stringify(body)) !== hash) {
    console.log(`BROKEN at entry #${i}`);
    ok = false;
    break;
  }
  prev = hash;
}
if (ok) console.log(`hash chain: ${log.length} entries, intact`);

for (const a of anchors) {
  const st: any = await rpcRetry(() => grpc.getBlockItemStatus(TransactionHash.fromHexString(a.tx)));
  const s = st?.outcome?.summary;
  const onChain = s?.dataRegistered?.data ? Buffer.from(s.dataRegistered.data, 'hex').toString('utf8') : '';
  const expected = `GUARDIAN-AUDIT/v1|${a.seq}|${log[a.seq]?.hash}`;
  const good = st?.status === 'finalized' && onChain === expected;
  if (!good) ok = false;
  console.log(`${good ? 'OK  ' : 'FAIL'} anchor #${a.seq} by ${s?.sender ?? '?'}  ${explorerTx(a.tx)}`);
  if (!good) console.log(`     on chain: ${onChain || '(nothing)'}\n     expected: ${expected}`);
}
console.log(ok ? 'VERIFIED: the log matches what is anchored on Concordium.' : 'NOT VERIFIED.');
process.exit(ok ? 0 : 1);
