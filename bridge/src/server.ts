// The bridge the Guardian wallet talks to. Starts three local services:
//   :8787 bridge API for the app (status, badge checks, paid calls within policy, audit, owner proof page)
//   :8790 x402 facilitator (sponsors the fees, so the agent never needs CCD for gas)
//   :8791 IBITI Risk Oracle (a second registered agent that sells risk readings over x402)
// The phone reaches the bridge over USB with `adb reverse tcp:8787 tcp:8787`.
import express from 'express';
import { balanceOf, loadAccount } from './chain.js';
import { explorerAccount } from './config.js';
import { anchor, anchors, entries, record, verifyChain } from './audit.js';
import { loadState } from './registry.js';
import { RISK_READING_PRICE, facilitatorApp, oracleApp, payAndCall, verifyBadge } from './x402.js';
import { PROVE_PAGE, currentProof, newRequest, verifyPresentation } from './owner-proof.js';

const BRIDGE_PORT = Number(process.env.BRIDGE_PORT ?? 8787);
const FACILITATOR_PORT = Number(process.env.FACILITATOR_PORT ?? 8790);
const ORACLE_PORT = Number(process.env.ORACLE_PORT ?? 8791);

/** Hard caps the bridge enforces on top of the app's own policy (microCCD). */
const HARD_MAX_PER_PAYMENT = BigInt(process.env.HARD_MAX_PER_PAYMENT ?? '5000000'); // 5 CCD
const HARD_DAILY_CAP = BigInt(process.env.HARD_DAILY_CAP ?? '20000000'); // 20 CCD

const owner = loadAccount('owner');
const agent = loadAccount('agent');
const sponsor = loadAccount('sponsor');
const oracle = loadAccount('oracle');

const state = () => loadState();
const guardianBadge = () => state()['guardian-agent.json']?.badge ?? '';
const oracleBadge = () => state()['risk-oracle.json']?.badge ?? '';

facilitatorApp(sponsor).listen(FACILITATOR_PORT, '127.0.0.1');
oracleApp(oracle, `http://127.0.0.1:${FACILITATOR_PORT}`).listen(ORACLE_PORT, '127.0.0.1');

const app = express();
// Only the wallet app and the bridge's own owner-proof page may call the bridge. A web page in
// the PC's browser could otherwise send a form POST to 127.0.0.1 and spend from the agent wallet:
// browsers always send Origin on cross-site POSTs, and a JSON body forces a CORS preflight,
// which fails because the bridge sends no CORS headers.
const SELF_ORIGINS = new Set([`http://127.0.0.1:${BRIDGE_PORT}`, `http://localhost:${BRIDGE_PORT}`]);
app.use((q, r, next) => {
  const origin = q.get('origin');
  if (origin && !SELF_ORIGINS.has(origin)) return r.status(403).json({ error: 'cross-origin requests are not allowed' });
  if (q.method === 'POST' && !q.is('application/json')) return r.status(415).json({ error: 'send JSON' });
  next();
});
app.use(express.json({ limit: '128kb' }));

app.get('/status', async (_q, r) => {
  const proof = currentProof();
  const last = anchors().at(-1);
  r.json({
    network: 'Concordium testnet',
    guardian: { badge: guardianBadge(), verdict: guardianBadge() ? await verifyBadge(guardianBadge()) : null },
    oracle: { badge: oracleBadge(), price: RISK_READING_PRICE },
    // A node hiccup must not take the whole status down: the balance is then unknown (null).
    agentWallet: {
      address: agent.address.address,
      balanceMicroCcd: await balanceOf(agent.address).then((b) => b.toString(), () => null),
      url: explorerAccount(agent.address.address),
    },
    owner: { address: owner.address.address, proof: proof ? { verified: proof.verified, statements: proof.statements, at: proof.verifiedAt, pinned: proof.onChain ? { recordUrl: proof.onChain.recordUrl, sha256: proof.onChain.sha256, tx: proof.onChain.txUrl } : null } : null },
    audit: { entries: entries().length, intact: verifyChain() === -1, lastAnchor: last ?? null },
  });
});

app.post('/badge/check', async (q, r) => {
  const badge = String(q.body?.badge ?? '');
  const v = await verifyBadge(badge);
  record(guardianBadge(), 'badge_check', { counterparty: badge, ok: v.ok, checks: v.checks, issues: v.issues });
  r.json(v);
});

function spentToday(): bigint {
  const day = new Date().toISOString().slice(0, 10);
  return entries()
    .filter((e) => e.type === 'payment' && e.ts.startsWith(day))
    .reduce((s, e) => s + BigInt(String(e.details.amountMicroCcd ?? '0')), 0n);
}

/**
 * Buys one risk reading from the oracle for a wallet request. The app sends its policy decision
 * (mode, PIN state, limits); the bridge re-checks the limits and refuses in Advisor mode.
 */
/**
 * Paid calls run one at a time, so two requests at once cannot both fit under the daily limit
 * (each would otherwise read the same "spent today" before either payment is recorded).
 */
let payQueue: Promise<unknown> = Promise.resolve();
function oneAtATime<T>(fn: () => Promise<T>): Promise<T> {
  const run = payQueue.then(fn, fn);
  payQueue = run.catch(() => undefined);
  return run;
}

app.post('/pay/risk-reading', (q, r) => oneAtATime(async () => {
  const { request, policy } = q.body ?? {};
  const price = BigInt(RISK_READING_PRICE);
  // A limit that is not a whole microCCD amount counts as zero: nothing fits, nothing is paid.
  const amount = (v: unknown, fallback: bigint) => {
    if (v === undefined || v === null) return fallback;
    return /^\d{1,20}$/.test(String(v)) ? BigInt(String(v)) : 0n;
  };
  const maxPer = amount(policy?.maxPerPaymentMicroCcd, HARD_MAX_PER_PAYMENT);
  const daily = amount(policy?.dailyLimitMicroCcd, HARD_DAILY_CAP);
  // The wallet's AI modes: advisor (only advises), manual (every payment confirmed with the PIN),
  // autonomous (pays by itself within the limits, unless the owner keeps the PIN on).
  const mode = String(policy?.mode ?? '');
  const refuse = (reason: string) => {
    record(guardianBadge(), 'payment_refused', { service: 'risk-reading', reason, priceMicroCcd: price.toString(), mode });
    r.status(403).json({ refused: true, reason });
  };

  if (!['advisor', 'manual', 'autonomous'].includes(mode)) return refuse('no wallet policy was sent');
  if (mode === 'advisor') return refuse('Advisor mode: the agent may suggest, not pay');
  if (mode === 'manual' && !policy?.pinConfirmed) return refuse('Manual mode: the owner has not confirmed with the PIN');
  if (mode === 'autonomous' && policy?.pinRequired && !policy?.pinConfirmed) {
    return refuse('the owner asked to confirm every AI payment with the PIN');
  }
  if (price > maxPer || price > HARD_MAX_PER_PAYMENT) return refuse('price is above the per-payment limit');
  if (spentToday() + price > daily || spentToday() + price > HARD_DAILY_CAP) return refuse('daily limit reached');

  const v = await verifyBadge(oracleBadge());
  record(guardianBadge(), 'badge_check', { counterparty: oracleBadge(), ok: v.ok, checks: v.checks, issues: v.issues });
  if (!v.ok) return refuse('the oracle does not carry a valid Concordium badge');

  record(guardianBadge(), 'policy_decision', { service: 'risk-reading', allowed: true, mode, priceMicroCcd: price.toString() });
  const paid = await payAndCall(agent, guardianBadge(), `http://127.0.0.1:${ORACLE_PORT}/risk-reading`, { request }, price.toString());
  if (paid.status !== 200) return refuse(`the oracle answered ${paid.status}: ${JSON.stringify(paid.data).slice(0, 200)}`);
  // Fail closed: a payment counts only with an on-chain settlement to point at.
  if (!paid.txHash) return refuse('the oracle answered without a settlement proof');
  record(guardianBadge(), 'payment', {
    service: 'risk-reading',
    counterparty: oracleBadge(),
    amountMicroCcd: price.toString(),
    tx: paid.txHash,
    result: { risk: paid.data?.risk, headline: paid.data?.headline },
  });
  r.json({ reading: paid.data, payment: { amountMicroCcd: price.toString(), tx: paid.txHash, url: paid.txUrl } });
}));

app.get('/audit', (_q, r) => r.json({ entries: entries(), anchors: anchors(), intact: verifyChain() === -1 }));
app.post('/audit/anchor', async (_q, r) => r.json(await anchor(owner)));

app.get('/owner/prove', (_q, r) => r.type('html').send(PROVE_PAGE));
app.get('/owner/request', async (_q, r) => r.json(await newRequest(owner.address.address, guardianBadge())));
app.post('/owner/verify', async (q, r) => {
  try {
    const proof = await verifyPresentation(String(q.body?.challenge ?? ''), q.body?.presentation);
    record(guardianBadge(), 'owner_proof', { verified: proof.verified, statements: proof.statements, credentialId: proof.credentialId });
    r.json(proof);
  } catch (e) {
    r.status(400).json({ verified: false, error: (e as Error).message });
  }
});

// Errors answer as JSON and never with a stack trace (Express's default page shows one outside production).
app.use((err: unknown, _q: express.Request, r: express.Response, _next: express.NextFunction) => {
  console.error(err);
  if (!r.headersSent) r.status(500).json({ error: 'internal error' });
});

app.listen(BRIDGE_PORT, '127.0.0.1', () => {
  console.log(`bridge on http://127.0.0.1:${BRIDGE_PORT}  (facilitator :${FACILITATOR_PORT}, oracle :${ORACLE_PORT})`);
});
