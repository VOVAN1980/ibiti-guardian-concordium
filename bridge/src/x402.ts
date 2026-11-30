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

/** Price of one risk reading, in microCCD (1 CCD = 1,000,000). */
export const RISK_READING_PRICE = '1000000';

// ---------------------------------------------------------------- facilitator

export function facilitatorApp(sponsor: LoadedAccount) {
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
  app.use(express.json({ limit: '256kb' }));
  app.get('/supported', (_q, r) => r.json(fac.getSupported()));
  app.post('/verify', async (q, r) => r.json(await fac.verify(q.body.paymentPayload, q.body.paymentRequirements)));
  app.post('/settle', async (q, r) => r.json(await fac.settle(q.body.paymentPayload, q.body.paymentRequirements)));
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
  const hit = badgeCache.get(badge);
  if (hit && Date.now() - hit.at < 5 * 60_000) return hit.v;
  const res: any = await mcp('check_badge', { id: badge });
  const r = res.result ?? res.verdict ?? res;
  const agent: any = await mcp('agent_by_token_address', { token_address: badge }).catch(() => ({}));
  const issues: string[] = r.issues ?? [];
  const checks = {
    trustedRegistry: r.registry_trusted ?? r.trusted_registry ?? r.badge_valid ?? false,
    active: (agent.status ?? agent.agent?.status ?? 'Active') === 'Active' && (r.active ?? true),
    sameUrl: r.uri_match ?? r.same_url ?? r.verification_present ?? false,
    sameBytes: r.hash_match ?? r.card_hash_match ?? r.extension_conformant ?? false,
    sameOwner: r.owner_match ?? r.same_owner ?? r.badge_valid ?? false,
  };
  const v: BadgeVerdict = {
    badge,
    ok: Boolean(r.badge_valid ?? r.valid) && issues.length === 0 && Object.values(checks).every(Boolean),
    checks,
    owner: agent.owner_account ?? agent.agent?.owner_account,
    agentWallet: agent.agent_wallet ?? agent.agentWallet ?? agent.agent?.agent_wallet,
    name: agent.name,
    issues,
  };
  badgeCache.set(badge, { at: Date.now(), v });
  return v;
}

/** Strips a CAIP-10 prefix ("ccd:<chain>:<addr>") down to the base58 address. */
const bare = (a?: string) => (a ?? '').split(':').pop() ?? '';

// ---------------------------------------------------------------- the oracle (seller)

export function oracleApp(oracle: LoadedAccount, facilitatorUrl: string) {
  const rs = new x402ResourceServer(new HTTPFacilitatorClient({ url: facilitatorUrl }));
  rs.register(NET, new ServerScheme() as any);

  const app = express();
  app.use(express.json({ limit: '64kb' }));

  // Serve only agents that carry a valid Concordium badge, and only when the payer is that badge's wallet.
  const badgeGate = async (req: Request, res: Response, next: NextFunction) => {
    const badge = String(req.header('x-agent-badge') ?? '');
    if (!badge) return res.status(401).json({ error: 'X-Agent-Badge header required: this service sells to verified agents only' });
    try {
      const v = await verifyBadge(badge);
      if (!v.ok) return res.status(403).json({ error: 'badge not valid', verdict: v });
      const sig = req.header('payment-signature') ?? req.header('x-payment');
      if (sig) {
        const payload = JSON.parse(Buffer.from(sig, 'base64').toString('utf8'));
        const payer = bare(payload?.payload?.sender);
        if (v.agentWallet && payer !== bare(v.agentWallet)) {
          return res.status(403).json({ error: 'payer is not the wallet of the presented badge' });
        }
      }
      res.locals.buyer = v;
      next();
    } catch (e) {
      res.status(502).json({ error: `badge check failed: ${(e as Error).message}` });
    }
  };

  app.use(
    '/risk-reading',
    badgeGate,
    paymentMiddleware(
      {
        'POST /risk-reading': {
          accepts: [{ scheme: 'exact', network: NET, payTo: oracle.address.address, price: { amount: RISK_READING_PRICE, asset: 'CCD' } }],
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
  return app;
}

// ---------------------------------------------------------------- the client (Guardian agent pays)

export interface PaidCall {
  status: number;
  data: any;
  txHash?: string;
  txUrl?: string;
  priceMicroCcd: string;
}

/** Pays one x402 call from the agent wallet, never above maxMicroCcd. */
export async function payAndCall(
  agent: LoadedAccount,
  badge: string,
  url: string,
  body: unknown,
  maxMicroCcd: string,
): Promise<PaidCall> {
  const client = new x402Client().setSpendControls({
    maxAmountPerPayment: false,
    allowedAssets: [{ network: 'ccd:*' as any, asset: 'CCD', maxAmountPerPayment: maxMicroCcd }],
  } as any);
  client.register('ccd:*' as any, new ClientScheme({
    accountAddress: AccountAddress.fromBase58(agent.address.address),
    signer: buildBasicAccountSigner(agent.signKeyHex),
  }) as any);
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
    priceMicroCcd: RISK_READING_PRICE,
  };
}
