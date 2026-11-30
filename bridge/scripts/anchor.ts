// Anchors the current audit-log head on Concordium (RegisterData) and prints the explorer link.
import { loadAccount } from '../src/chain.js';
import { anchor, verifyChain } from '../src/audit.js';
if (verifyChain() !== -1) throw new Error('audit chain is broken; not anchoring');
console.log(await anchor(loadAccount('owner')));
