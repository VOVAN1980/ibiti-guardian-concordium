// Prints the on-chain agent record for a badge (owner, wallet, status).
import { mcp } from '../src/mcp.js';
console.log(JSON.stringify(await mcp('agent_by_token_address', { token_address: process.argv[2] }), null, 2));
