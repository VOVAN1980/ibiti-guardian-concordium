// End-to-end demo against a running bridge (npm start in another terminal), the same calls the
// wallet makes: badge check, a paid risk reading inside the owner's policy, a refusal over a limit,
// and an on-chain anchor of the audit log. Prints explorer links.
// Usage: npm run demo
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { DATA_DIR } from '../src/config.js';

const B = process.env.BRIDGE ?? 'http://127.0.0.1:8787';
const TOKEN = readFileSync(path.join(DATA_DIR, 'app-token.txt'), 'utf8').trim();
const call = async (p: string, body?: unknown) => {
  const r = await fetch(B + p, body === undefined
    ? { headers: { 'X-Guardian-Token': TOKEN } }
    : { method: 'POST', headers: { 'X-Guardian-Token': TOKEN, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  return { status: r.status, body: (await r.json().catch(() => null)) as any };
};

// An unlimited USDT approval on BNB Chain to an unknown spender: the classic drainer request.
const request = {
  method: 'eth_sendTransaction', chainId: 56,
  params: [{ to: '0x55d398326f99059fF775485246999027B3197955',
    data: '0x095ea7b3000000000000000000000000000000000000000000000000000000000000deadffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff' }],
};
const policy = (o: Record<string, unknown> = {}) => ({
  mode: 'autonomous', pinRequired: false, pinConfirmed: false,
  maxPerPaymentMicroCcd: '2000000', dailyLimitMicroCcd: '10000000', confirmedPriceMicroCcd: '1000000', ...o,
});

const st = await call('/status');
console.log(`1. Guardian agent ${st.body.guardian.badge}: verified ${st.body.guardian.verdict.ok}; owner proof ${st.body.owner.proof?.verified}`);
const oracle = st.body.oracle.badge;
const v = await call('/badge/check', { badge: oracle });
console.log(`2. Risk Oracle ${oracle}: ${Object.values(v.body.checks).filter(Boolean).length}/5 checks, trusted ${v.body.ok}`);
const allowed = { allowedAgents: [oracle] }; // the owner's list of agents the AI may pay
const paid = await call('/pay/risk-reading', { request, policy: policy(allowed) });
console.log(paid.status === 200
  ? `3. Paid 1 CCD over x402 (fee sponsored): risk ${paid.body.reading.risk.toUpperCase()}  ${paid.body.payment.url}`
  : `3. Not paid: ${JSON.stringify(paid.body)}`);
// The same reading paid in EUDemo, Concordium's allow-listed test euro stablecoin (a protocol-level token).
const stable = await call('/pay/risk-reading', {
  request,
  policy: policy({ ...allowed, asset: 'EUDemo', maxPerPayment: '500000', dailyLimit: '2000000', confirmedPrice: '100000' }),
});
console.log(stable.status === 200
  ? `   Paid 0.10 EUDemo (stablecoin, fee sponsored): risk ${stable.body.reading.risk.toUpperCase()}  ${stable.body.payment.url}`
  : `   Not paid in EUDemo: ${JSON.stringify(stable.body)}`);
const refused = await call('/pay/risk-reading', { request, policy: policy({ ...allowed, maxPerPaymentMicroCcd: '500000' }) });
console.log(`4. With a 0.5 CCD limit: ${refused.status === 403 ? 'REFUSED' : 'paid?!'} (${refused.body?.reason})`);
const notAllowed = await call('/pay/risk-reading', { request, policy: policy({ allowedAgents: [] }) });
console.log(`   Oracle not on the owner's allowed list: ${notAllowed.status === 403 ? 'REFUSED' : 'paid?!'} (${notAllowed.body?.reason})`);
await new Promise((r) => setTimeout(r, 31_000)); // the bridge anchors at most every 30 s
const a = await call('/audit/anchor', {});
console.log(`5. Audit log anchored on Concordium at entry #${a.body?.seq}: ${a.body?.url}`);
