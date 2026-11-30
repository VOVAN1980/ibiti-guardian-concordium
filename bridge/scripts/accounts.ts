// Shows the role accounts (addresses and balances only, never keys) and asks the testnet
// faucet for CCD for any account that has none yet.
import { balanceOf, loadAccount, requestTestCcd, type Role } from '../src/chain.js';
const roles: Role[] = ['owner', 'agent', 'sponsor', 'oracle'];
for (const role of roles) {
  const a = loadAccount(role);
  let bal = await balanceOf(a.address);
  if (bal === 0n && process.argv.includes('--fund')) {
    const status = await requestTestCcd(a.address.address);
    console.log(`  faucet for ${role}: HTTP ${status}`);
  }
  console.log(`${role.padEnd(8)} ${a.address.address}  ${(Number(bal) / 1e6).toFixed(2)} CCD`);
}
