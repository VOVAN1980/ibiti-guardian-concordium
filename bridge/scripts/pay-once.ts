// One paid risk reading against a running bridge, in the asset given (CCD or EUDemo), with the same
// policy the wallet would send in «Autonomous» mode. Prints the bridge's answer.
// Usage: npx tsx scripts/pay-once.ts EUDemo
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { DATA_DIR } from '../src/config.js';

const asset = process.argv[2] === 'CCD' ? 'CCD' : 'EUDemo';
const B = process.env.BRIDGE ?? 'http://127.0.0.1:8787';
const TOKEN = readFileSync(path.join(DATA_DIR, 'app-token.txt'), 'utf8').trim();
const headers = { 'X-Guardian-Token': TOKEN, 'Content-Type': 'application/json' };

const st = await (await fetch(`${B}/status`, { headers })).json();
const oracle = st.oracle.badge;
const price = st.oracle.prices?.[asset];
console.log(`oracle ${oracle}, price ${price} (${asset}); agent EUDemo ${st.agentWallet.tokens?.EUDemo}; spent today ${JSON.stringify(st.spentToday)}`);

const request = {
  method: 'eth_sendTransaction', chainId: 56,
  params: [{ to: '0x55d398326f99059fF775485246999027B3197955',
    data: '0x095ea7b3000000000000000000000000000000000000000000000000000000000000deadffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff' }],
};
const policy = {
  mode: 'autonomous', pinRequired: false, pinConfirmed: false, allowedAgents: [oracle], asset,
  maxPerPayment: asset === 'CCD' ? '2000000' : '500000',
  dailyLimit: asset === 'CCD' ? '10000000' : '2000000',
  confirmedPrice: price,
};
const r = await fetch(`${B}/pay/risk-reading`, { method: 'POST', headers, body: JSON.stringify({ request, policy }) });
console.log(r.status, JSON.stringify(await r.json(), null, 1).slice(0, 1500));
process.exit(0);
