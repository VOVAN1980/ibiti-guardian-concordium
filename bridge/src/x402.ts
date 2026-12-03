// x402 on Concordium: our own facilitator (sponsors fees), the IBITI Risk Oracle (sells risk
// readings, serves only badge-holding agents whose badge wallet is the payer), and the client
// the Guardian agent pays with.
import express, { type Request, type Response, type NextFunction } from 'express';
import { AccountAddress, buildBasicAccountSigner } from '@concordium/web-sdk';
import {
  CONCORDIUM_TESTNET_CAIP2,
  getConcordiumGrpcUrl,
  getExplorerTxUrl,
  parseGrpcUrl,
  toConcordiumFacilitatorSigner,
} from '@x402/concordium';
import { ExactConcordiumScheme as FacilitatorScheme } from '@x402/concordium/exact/facilitator';
import { ExactConcordiumScheme as ServerScheme } from '@x402/concordium/exact/server';
import { ExactConcordiumScheme as ClientScheme } from '@x402/concordium/exact/client';
import { x402Facilitator } from '@x402/core/facilitator';
import { HTTPFacilitatorClient } from '@x402/core/server';
import { paymentMiddleware, x402ResourceServer } from '@x402/express';
import { decodePaymentResponseHeader, wrapFetchWithPayment, x402Client } from '@x402/fetch';
import type { LoadedAccount } from './chain.js';
import { mcp } from './mcp.js';
// @ts-ignore vendored plain JS
import { analyze } from '../vendor/guardian-analyzer/index.js';

export const NET = CONCORDIUM_TESTNET_CAIP2;
const [grpcHost, grpcPort] = parseGrpcUrl(getConcordiumGrpcUrl(NET));

/**
 * What the agent may pay with: native CCD, or EUDemo, Concordium's allow-listed test euro stablecoin
 * (a protocol-level token). Both use 6 decimals, so amounts are in millionths of the asset.
 */
export type PayAsset = 'CCD' | 'EUDemo';
export const PAY_ASSETS: readonly PayAsset[] = ['CCD', 'EUDemo'];
export const isPayAsset = (a: unknown): a is PayAsset => PAY_ASSETS.includes(a as PayAsset);

/** Price of one risk reading per asset, in millionths: 1 CCD, or 0.10 EUDemo. */
export const PRICES: Record<PayAsset, string> = { CCD: '1000000', EUDemo: '100000' };

/** Price of one risk reading in microCCD (kept for older wallet builds). */
export const RISK_READING_PRICE = PRICES.CCD;

/** The asset a payment requirement names: CCD may come as "" or "CCD". */
const assetOf = (a: unknown): string => (String(a ?? '').trim() === '' ? 'CCD' : String(a).trim()).toUpperCase();

/**
 * The facilitator and the oracle serve local programs only: a request a browser sends (it carries
 * Origin) or one addressed to another host name (DNS rebinding) is refused.
 */
export function localOnly(req: Request, res: Response, next: NextFunction) {
  if (req.get('origin')) return res.status(403).json({ error: 'cross-origin requests are not allowed' });
  if (!['127.0.0.1', 'localhost'].includes(req.hostname)) return res.status(403).json({ error: 'unexpected host' });
  next();
}

// ---------------------------------------------------------------- facilitator

/** Sponsors the fees of payments to [payTo] only, never of anything else a local program asks for. */
export function facilitatorApp(sponsor: LoadedAccount, payTo: string) {
  const fac = new x402Facilitator();
  fac.register(
    NET,
    new FacilitatorScheme({
      signer: toConcordiumFacilitatorSigner(sponsor.address.address, sponsor.signKeyHex, {
        host: grpcHost,
        port: Number(grpcPort),
        useTls: true,
      }),
    }) as any,
  );
  const app = express();
  app.use(localOnly);
  app.use(express.json({ limit: '256kb' }));
  const toOracle = (q: Request) => bare(String(q.body?.paymentRequirements?.payTo ?? '')) === bare(payTo);
  app.get('/supported', (_q, r) => r.json(fac.getSupported()));
  app.post('/verify', async (q, r) => {
    if (!toOracle(q)) return r.status(403).json({ isValid: false, invalidReason: 'this facilitator sponsors payments to the oracle only' });
    // Verifying only reads the chain, so a dropped node connection (the public testnet node resets
    // idle ones) is retried. Settling is never retried: it submits a transaction.
    let result: any;
    for (let attempt = 1; attempt <= 3; attempt++) {
      result = await fac.verify(q.body.paymentPayload, q.body.paymentRequirements);
      const reason = String(result?.invalidReason ?? '');
      // token_decimals_lookup_failed: reading a stablecoin's decimals hit the same dropped connection.
      if (result?.isValid || !/ECONNRESET|UNAVAILABLE|socket hang up|DEADLINE_EXCEEDED|token_decimals_lookup_failed/i.test(reason)) break;
      await new Promise((res) => setTimeout(res, 400 * attempt));
    }
    r.json(result);
  });
  app.post('/settle', async (q, r) => {
    if (!toOracle(q)) return r.status(403).json({ success: false, errorReason: 'this facilitator sponsors payments to the oracle only' });
    r.json(await fac.settle(q.body.paymentPayload, q.body.paymentRequirements));
  });
  app.use(jsonErrors);
  return app;
}

// ---------------------------------------------------------------- badge checks

export interface BadgeVerdict {
  badge: string;
  ok: boolean;
  /** The five checks: trusted registry, active, same URL, same bytes, same owner. */
  checks: Record<string, boolean>;
  owner?: string;
  agentWallet?: string;
  name?: string;
  issues: string[];
}

const badgeCache = new Map<string, { at: number; v: BadgeVerdict }>();

/** Asks the registry (via the hosted MCP server) whether a badge is valid and active. */
export async function verifyBadge(badge: string): Promise<BadgeVerdict> {
  if (!/^[A-Za-z0-9]{1,64}$/.test(badge)) return failedVerdict(badge.slice(0, 64), 'not a badge id');
  const hit = badgeCache.get(badge);
  if (hit && Date.now() - hit.at < 2 * 60_000) return hit.v;
  // The hosted checker reads the chain through its own node; retry its transient RPC failures.
  let r: any = {};
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      r = await mcp('check_badge', { id: badge });
    } catch (e) {
      // Not a badge at all, or the registry is unreachable: fail closed, never throw.
      return failedVerdict(badge, (e as Error).message);
    }
    const transient = (r.issues ?? []).some((i: any) => /RPC|Bad Gateway|timed out|unavailable/i.test(String(i?.message ?? i)));
    if (!transient) break;
    await new Promise((res) => setTimeout(res, 2000 * (attempt + 1)));
  }
  const c: any = r.checks ?? {};
  const agent: any = await mcp('agent_by_token_address', { token_address: badge }).catch(() => ({}));
  const issues: string[] = (r.issues ?? []).map((i: any) => (typeof i === 'string' ? i : String(i?.message ?? JSON.stringify(i))));
  const agentWallet: string | undefined = agent.agent_wallet ?? agent.agentWallet ?? agent.metadata?.agentWallet;
  // Without the badge's wallet we cannot tell who may pay for it: not verified (fail closed).
  if (!agentWallet) issues.push('the agent wallet of this badge could not be read');
  const checks = {
    trustedRegistry: Boolean(c.on_chain_agent_found && c.contracts_match),
    active: Boolean(c.status_active),
    sameUrl: Boolean(c.has_agent_uri && c.card_fetched && c.verify_url_matches),
    sameBytes: Boolean(c.hash_matches_on_chain),
    sameOwner: Boolean(c.owner_matches),
  };
  const v: BadgeVerdict = {
    badge,
    ok: r.badge_valid === true && issues.length === 0 && Object.values(checks).every(Boolean),
    checks,
    owner: r.on_chain?.owner_account ?? agent.owner_account,
    agentWallet,
    name: agent.name,
    issues,
  };
  if (v.ok) badgeCache.set(badge, { at: Date.now(), v }); // never remember a failure
  return v;
}

/** Errors answer as JSON, never as Express's HTML page with a stack trace. */
export function jsonErrors(err: unknown, _q: Request, r: Response, _next: NextFunction) {
  console.error(err);
  if (!r.headersSent) r.status(500).json({ error: 'internal error' });
}

function failedVerdict(badge: string, why: string): BadgeVerdict {
  return {
    badge,
    ok: false,
    checks: { trustedRegistry: false, active: false, sameUrl: false, sameBytes: false, sameOwner: false },
    issues: [why.replace(/^check_badge:\s*/, '').slice(0, 300)],
  };
}

/** Strips a CAIP-10 prefix ("ccd:<chain>:<addr>") down to the base58 address. */
const bare = (a?: string) => (a ?? '').split(':').pop() ?? '';

// ---------------------------------------------------------------- the oracle (seller)

export function oracleApp(oracle: LoadedAccount, facilitatorUrl: string) {
  const rs = new x402ResourceServer(new HTTPFacilitatorClient({ url: facilitatorUrl }));
  rs.register(NET, new ServerScheme() as any);

  const app = express();
  // Exact paths only: "/Risk-Reading" or "/risk-reading/" must not slip past the badge gate.
  app.set('case sensitive routing', true);
  app.set('strict routing', true);
  app.use(localOnly);
  app.use(express.json({ limit: '64kb' }));

  /** Payments in flight or already served (payer:nonce): one payment buys one reading. */
  const used = new Set<string>();

  // Serve only agents that carry a valid Concordium badge, and only when the payer is that badge's wallet.
  const badgeGate = async (req: Request, res: Response, next: NextFunction) => {
    const badge = String(req.header('x-agent-badge') ?? '');
    if (!badge) return res.status(401).json({ error: 'X-Agent-Badge header required: this service sells to verified agents only' });
    try {
      const v = await verifyBadge(badge);
      if (!v.ok) return res.status(403).json({ error: 'badge not valid', verdict: v });
      const sig = req.header('payment-signature') ?? req.header('x-payment');
      if (sig) {
        // The payer is the sender of the sponsored transaction inside the x402 payload.
        const payload = JSON.parse(Buffer.from(sig, 'base64').toString('utf8'));
        const st = payload?.payload?.signedTransaction;
        const tx = typeof st === 'string' ? JSON.parse(st) : st;
        const payer = bare(String(tx?.header?.sender ?? payload?.payload?.sender ?? ''));
        if (!v.agentWallet || payer !== bare(v.agentWallet)) {
          return res.status(403).json({ error: 'payer is not the wallet of the presented badge' });
        }
        const key = `${payer}:${String(tx?.header?.nonce ?? sig)}`;
        if (used.has(key)) return res.status(409).json({ error: 'this payment was already used' });
        used.add(key);
        // A payment that did not buy a reading may be retried; a served one never again.
        res.on('finish', () => {
          if (res.statusCode !== 200) used.delete(key);
        });
      }
      res.locals.buyer = v;
      next();
    } catch (e) {
      res.status(502).json({ error: `badge check failed: ${(e as Error).message}` });
    }
  };

  // Order matters: the badge gate runs first (no payment is taken from an agent we will not serve),
  // then x402 demands and settles the payment, then the handler. Both are mounted at the app root
  // so the payment middleware sees the full path it is configured for.
  app.use(badgeGate);
  app.use(
    paymentMiddleware(
      {
        'POST /risk-reading': {
          // The buyer pays either 1 CCD or 0.10 EUDemo (the stablecoin), whichever its owner chose.
          accepts: PAY_ASSETS.map((asset) => ({
            scheme: 'exact',
            network: NET,
            payTo: oracle.address.address,
            price: { amount: PRICES[asset], asset },
          })),
          description: 'Plain-language risk reading of one wallet request',
          mimeType: 'application/json',
        },
      } as any,
      rs,
    ),
  );

  app.post('/risk-reading', (req, res) => {
    const reading = analyze(req.body?.request ?? {});
    res.json({
      risk: reading.risk,
      headline: reading.headline,
      reasons: reading.reasons ?? [],
      warnings: reading.warnings ?? [],
      buyer: res.locals.buyer?.badge,
    });
  });
  app.use(jsonErrors);
  return app;
}

// ---------------------------------------------------------------- the client (Guardian agent pays)

export interface PaidCall {
  status: number;
  data: any;
  txHash?: string;
  txUrl?: string;
  asset: PayAsset;
  /** The price paid, in millionths of the asset. */
  amount: string;
}

/** Pays one x402 call from the agent wallet in the given asset, never above maxAmount (millionths). */
export async function payAndCall(
  agent: LoadedAccount,
  badge: string,
  url: string,
  body: unknown,
  maxAmount: string,
  payTo: string,
  asset: PayAsset = 'CCD',
): Promise<PaidCall> {
  const client = new x402Client().setSpendControls({
    maxAmountPerPayment: false,
    allowedAssets: [{ network: 'ccd:*' as any, asset, maxAmountPerPayment: maxAmount }],
  } as any);
  client.register('ccd:*' as any, new ClientScheme({
    accountAddress: AccountAddress.fromBase58(agent.address.address),
    signer: buildBasicAccountSigner(agent.signKeyHex),
  }) as any);
  // Pay only the wallet of the badge we verified, only in the asset the owner chose, never above the cap.
  client.onBeforePaymentCreation(async (ctx: any) => {
    const req = ctx?.selectedRequirements ?? {};
    if (bare(String(req.payTo ?? '')) !== bare(payTo)) {
      return { abort: true, reason: 'the service asked to be paid to a wallet other than its badge wallet' };
    }
    if (assetOf(req.asset) !== asset.toUpperCase()) {
      return { abort: true, reason: `the service asked for ${assetOf(req.asset)}, the owner chose ${asset}` };
    }
    const amount = String(req.amount ?? req.maxAmountRequired ?? '');
    if (!/^\d{1,20}$/.test(amount) || BigInt(amount) > BigInt(maxAmount)) {
      return { abort: true, reason: 'the service asked for more than the confirmed price' };
    }
    return undefined;
  });
  const pay = wrapFetchWithPayment(fetch, client as any);
  const res = await pay(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Agent-Badge': badge },
    body: JSON.stringify(body),
  });
  const header = res.headers.get('payment-response') ?? res.headers.get('x-payment-response');
  const settle: any = header ? decodePaymentResponseHeader(header) : undefined;
  const txHash: string | undefined = settle?.transaction ?? settle?.txHash;
  return {
    status: res.status,
    data: await res.json().catch(() => null),
    txHash,
    txUrl: txHash ? getExplorerTxUrl(NET, txHash) : undefined,
    asset,
    amount: PRICES[asset],
  };
}
