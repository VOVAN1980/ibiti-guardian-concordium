// Prints the CCD and protocol-level token (PLT) balances of the bridge's accounts.
// Usage: npx tsx scripts/token-balances.ts
import { grpc, loadAccount, rpcRetry } from '../src/chain.js';

for (const name of ['owner', 'agent', 'sponsor', 'oracle'] as const) {
  const acc = loadAccount(name);
  const info: any = await rpcRetry(() => grpc.getAccountInfo(acc.address));
  const tokens = (info.accountTokens ?? []).map((t: any) => {
    const b = t.state?.balance;
    return `${String(t.id)}: ${String(b?.value ?? '?')} (decimals ${String(b?.decimals ?? '?')}) state ${JSON.stringify(t.state?.moduleState ?? {})}`;
  });
  const ccd = Number(info.accountAmount?.microCcdAmount ?? info.accountAmount?.value ?? 0) / 1e6;
  console.log(`${name.padEnd(8)} ${acc.address.address.slice(0, 8)}…  CCD ${ccd}  ${tokens.join(' | ') || 'no tokens'}`);
}
process.exit(0);
