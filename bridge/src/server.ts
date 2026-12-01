// The bridge the Guardian wallet talks to. Starts three local services:
//   :8787 bridge API for the app (status, badge checks, paid calls within policy, audit, owner proof page)
//   :8790 x402 facilitator (sponsors the fees, so the agent never needs CCD for gas)
//   :8791 IBITI Risk Oracle (a second registered agent that sells risk readings over x402)
// The phone reaches the bridge over USB with `adb reverse tcp:8787 tcp:8787`.
import { randomBytes, timingSafeEqual } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import express from 'express';
import type { Server } from 'node:http';
import { balanceOf, loadAccount } from './chain.js';
import { DATA_DIR, explorerAccount } from './config.js';
import { anchor, anchors, entries, record, verifyChain } from './audit.js';
import { loadState } from './registry.js';
import { RISK_READING_PRICE, facilitatorApp, jsonErrors, oracleApp, payAndCall, verifyBadge } from './x402.js';
import { PROVE_PAGE, currentProof, newRequest, verifyPresentation } from './owner-proof.js';
import { EVM_NAMESPACE, complete as completeEvmLink, currentLink, keyMessage, linkUrls, prepare as prepareEvmLink } from './evm-link.js';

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

/**
 * The app token pairs the wallet build with this bridge: every API call carries it in
 * X-Guardian-Token. Created once in data/app-token.txt (never committed); the wallet is built with
 * --dart-define=CONCORDIUM_BRIDGE_TOKEN=<that value>. Other programs on the PC or the phone
 * (adb reverse exposes the port to every app there) cannot call the bridge without it.
 */
function appToken(): string {
  const file = path.join(DATA_DIR, 'app-token.txt');
  if (!existsSync(file)) {
    mkdirSync(DATA_DIR, { recursive: true });
    writeFileSync(file, randomBytes(24).toString('hex') + '\n', { mode: 0o600 });
  }
  return readFileSync(file, 'utf8').trim();
}
const TOKEN = Buffer.from(appToken());
const tokenOk = (given: string | undefined) => {
  const b = Buffer.from(given ?? '');
  return b.length === TOKEN.length && timingSafeEqual(b, TOKEN);
};

/** A port that is already taken must stop the bridge, not leave another program answering the wallet. */
function listenOrExit(app: express.Express, port: number, what: string): Server {
  const server = app.listen(port, '127.0.0.1');
  server.on('error', (e) => {
    console.error(`${what} cannot listen on 127.0.0.1:${port}: ${(e as Error).message}`);
    process.exit(1);
  });
  return server;
}

listenOrExit(facilitatorApp(sponsor, oracle.address.address), FACILITATOR_PORT, 'facilitator');
listenOrExit(oracleApp(oracle, `http://127.0.0.1:${FACILITATOR_PORT}`), ORACLE_PORT, 'oracle');

const app = express();
// Only the paired wallet app and the bridge's own owner-proof page may call the bridge:
// - a browser page sends Origin, so anything but the bridge's own page is refused;
// - a JSON body forces a CORS preflight, which fails because the bridge sends no CORS headers;
// - the API itself needs the app token. The owner-proof page and its two calls do not: they move
//   no money, and only a valid proof from the owner's Concordium wallet is ever stored.
const SELF_ORIGINS = new Set([`http://127.0.0.1:${BRIDGE_PORT}`, `http://localhost:${BRIDGE_PORT}`]);
const PROOF_PATHS = new Set(['/owner/prove', '/owner/request', '/owner/verify']);
app.set('case sensitive routing', true);
app.set('strict routing', true);
app.use((q, r, next) => {
  const origin = q.get('origin');
  if (origin && !SELF_ORIGINS.has(origin)) return r.status(403).json({ error: 'cross-origin requests are not allowed' });
  if (!['127.0.0.1', 'localhost'].includes(q.hostname)) return r.status(403).json({ error: 'unexpected host' });
  if (q.method === 'POST' && !q.is('application/json')) return r.status(415).json({ error: 'send JSON' });
  if (!PROOF_PATHS.has(q.path) && !tokenOk(q.get('x-guardian-token'))) {
    return r.status(401).json({ error: 'this bridge answers its paired wallet app only' });
  }
  next();
});
app.use(express.json({ limit: '32kb' }));

/** What the agent paid today (UTC), including payments whose outcome is not confirmed yet. */
function spentToday(): bigint {
  const day = new Date().toISOString().slice(0, 10);
  return entries()
    .filter((e) => (e.type === 'payment' || e.type === 'payment_unconfirmed') && e.ts.startsWith(day))
    .reduce((s, e) => s + BigInt(String(e.details.amountMicroCcd ?? '0')), 0n);
}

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
    spentTodayMicroCcd: spentToday().toString(),
    evmLink: (() => {
      const l = currentLink();
      return l ? { address: l.address, namespace: l.namespace, register: linkUrls(l).register, reference: linkUrls(l).reference } : null;
    })(),
    owner: {
      address: owner.address.address,
      proof: proof
        ? {
            verified: proof.verified,
            statements: proof.statements,
            at: proof.verifiedAt,
            pinned: proof.onChain ? { recordUrl: proof.onChain.recordUrl, sha256: proof.onChain.sha256, tx: proof.onChain.txUrl } : null,
          }
        : null,
    },
    audit: { entries: entries().length, intact: verifyChain() === -1, lastAnchor: last ?? null },
  });
});

app.post('/badge/check', async (q, r) => {
  const badge = String(q.body?.badge ?? '').trim().slice(0, 64);
  const v = await verifyBadge(badge);
  record(guardianBadge(), 'badge_check', { counterparty: badge, ok: v.ok, checks: v.checks, issues: v.issues.slice(0, 5) });
  r.json(v);
});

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

/**
 * Buys one risk reading from the oracle for a wallet request. The app sends its policy decision
 * (mode, PIN state, limits, the price the owner confirmed); the bridge re-checks it and adds hard caps.
 * The bridge trusts the paired app for the PIN itself: the PIN is entered in the app, not here.
 */
app.post('/pay/risk-reading', (q, r) =>
  oneAtATime(async () => {
    const { request, policy } = q.body ?? {};
    const price = BigInt(RISK_READING_PRICE);
    // An amount that is not a whole microCCD number counts as zero: nothing fits, nothing is paid.
    const amount = (v: unknown, fallback: bigint) => {
      if (v === undefined || v === null) return fallback;
      return /^\d{1,20}$/.test(String(v)) ? BigInt(String(v)) : 0n;
    };
    const maxPer = amount(policy?.maxPerPaymentMicroCcd, HARD_MAX_PER_PAYMENT);
    const daily = amount(policy?.dailyLimitMicroCcd, HARD_DAILY_CAP);
    const confirmed = amount(policy?.confirmedPriceMicroCcd, 0n);
    // The wallet's AI modes: advisor (only advises), manual (every payment confirmed with the PIN),
    // autonomous (pays by itself within the limits, unless the owner keeps the PIN on).
    const mode = String(policy?.mode ?? '');
    const pinConfirmed = policy?.pinConfirmed === true;
    const refuse = (reason: string) => {
      record(guardianBadge(), 'payment_refused', { service: 'risk-reading', reason, priceMicroCcd: price.toString(), mode });
      r.status(403).json({ refused: true, reason });
    };

    if (!['advisor', 'manual', 'autonomous'].includes(mode)) return refuse('no wallet policy was sent');
    if (mode === 'advisor') return refuse('Advisor mode: the agent may suggest, not pay');
    if (mode === 'manual' && !pinConfirmed) return refuse('Manual mode: the owner has not confirmed with the PIN');
    if (mode === 'autonomous' && policy?.pinRequired !== false && !pinConfirmed) {
      return refuse('the owner asked to confirm every AI payment with the PIN');
    }
    if (price > confirmed) return refuse('the price is above what the wallet confirmed');
    if (price > maxPer || price > HARD_MAX_PER_PAYMENT) return refuse('price is above the per-payment limit');
    const spent = spentToday();
    if (spent + price > daily || spent + price > HARD_DAILY_CAP) return refuse('daily limit reached');

    const v = await verifyBadge(oracleBadge());
    record(guardianBadge(), 'badge_check', { counterparty: oracleBadge(), ok: v.ok, checks: v.checks, issues: v.issues.slice(0, 5) });
    if (!v.ok || !v.agentWallet) return refuse('the oracle does not carry a valid Concordium badge');

    record(guardianBadge(), 'policy_decision', { service: 'risk-reading', allowed: true, mode, priceMicroCcd: price.toString() });
    let paid;
    try {
      paid = await payAndCall(agent, guardianBadge(), `http://127.0.0.1:${ORACLE_PORT}/risk-reading`, { request }, price.toString(), v.agentWallet);
    } catch (e) {
      return refuse(`payment not made: ${(e as Error).message.slice(0, 200)}`);
    }
    if (paid.txHash && entries().some((e) => e.details?.tx === paid.txHash)) {
      return refuse('this settlement was already counted');
    }
    if (paid.status !== 200) {
      // A transaction that was submitted may still finalize: count it until proven otherwise.
      if (paid.txHash) {
        record(guardianBadge(), 'payment_unconfirmed', {
          service: 'risk-reading',
          counterparty: oracleBadge(),
          amountMicroCcd: price.toString(),
          tx: paid.txHash,
        });
      }
      return refuse(`the oracle answered ${paid.status}: ${JSON.stringify(paid.data).slice(0, 200)}`);
    }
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
  }),
);

/**
 * A payment the wallet refused on its own (AI mode, PIN declined, over a limit, EPK paused) never reaches
 * /pay, so the wallet reports it here: every refusal lands in the same hash-chained log.
 */
app.post('/audit/refusal', (q, r) => {
  const b = q.body ?? {};
  const text = (v: unknown, n: number) => String(v ?? '').slice(0, n);
  const price = /^\d{1,20}$/.test(String(b.priceMicroCcd ?? '')) ? String(b.priceMicroCcd) : null;
  const e = record(guardianBadge(), 'payment_refused', {
    service: text(b.service, 40) || 'risk-reading',
    reason: text(b.reason, 300),
    mode: text(b.mode, 20),
    priceMicroCcd: price,
    by: 'wallet',
  });
  r.json({ seq: e.seq });
});

/**
 * Links the wallet's EVM address to the Guardian agent (CIS-8 + external reference), in two signed steps.
 * Step 1 returns the message to sign; step 2 its signature; step 3 the signature of the canonical bytes.
 */
const EVM_ADDRESS = /^0x[0-9a-fA-F]{40}$/;
app.post('/evm-link/message', (q, r) => {
  const address = String(q.body?.address ?? '');
  if (!EVM_ADDRESS.test(address)) return r.status(400).json({ error: 'not an EVM address' });
  r.json({ message: keyMessage(address, guardianBadge()), namespace: EVM_NAMESPACE });
});
app.post('/evm-link/prepare', async (q, r) => {
  const address = String(q.body?.address ?? '');
  if (!EVM_ADDRESS.test(address)) return r.status(400).json({ error: 'not an EVM address' });
  try {
    r.json(await prepareEvmLink(address, String(q.body?.signature ?? ''), owner, guardianBadge()));
  } catch (e) {
    r.status(400).json({ error: (e as Error).message });
  }
});
app.post('/evm-link/complete', async (q, r) => {
  const address = String(q.body?.address ?? '');
  const tokenId = state()['guardian-agent.json']?.tokenId;
  if (!EVM_ADDRESS.test(address) || !tokenId) return r.status(400).json({ error: 'not an EVM address or no agent' });
  try {
    const link = await completeEvmLink(address, String(q.body?.signature ?? ''), owner, tokenId);
    record(guardianBadge(), 'evm_link', { address: link.address, namespace: link.namespace, registerTx: link.registerTx, referenceTx: link.referenceTx });
    r.json({ ...link, urls: linkUrls(link) });
  } catch (e) {
    r.status(400).json({ error: (e as Error).message.slice(0, 300) });
  }
});

app.get('/audit', (_q, r) => r.json({ entries: entries(), anchors: anchors(), intact: verifyChain() === -1 }));

let lastAnchorAt = 0;
app.post('/audit/anchor', async (_q, r) => {
  // Never certify a log that does not verify; and at most one anchor transaction every 30 s.
  if (verifyChain() !== -1) return r.status(409).json({ error: 'the audit log does not verify; not anchoring' });
  if (Date.now() - lastAnchorAt < 30_000) return r.json(anchors().at(-1) ?? null);
  const a = await anchor(owner);
  lastAnchorAt = Date.now(); // only after a successful anchor: a failed one may be retried at once
  r.json(a);
});

app.get('/owner/prove', (_q, r) => r.type('html').send(PROVE_PAGE));
app.post('/owner/request', async (_q, r) => r.json(await newRequest(owner.address.address, guardianBadge())));
app.post('/owner/verify', async (q, r) => {
  try {
    const proof = await verifyPresentation(String(q.body?.challenge ?? ''), q.body?.presentation);
    record(guardianBadge(), 'owner_proof', { verified: proof.verified, statements: proof.statements, credentialId: proof.credentialId });
    r.json(proof);
  } catch (e) {
    r.status(400).json({ verified: false, error: (e as Error).message });
  }
});

app.use(jsonErrors);

listenOrExit(app, BRIDGE_PORT, 'bridge').on('listening', () => {
  console.log(`bridge on http://127.0.0.1:${BRIDGE_PORT}  (facilitator :${FACILITATOR_PORT}, oracle :${ORACLE_PORT})`);
  console.log(`app token: ${path.join(DATA_DIR, 'app-token.txt')}`);
});
