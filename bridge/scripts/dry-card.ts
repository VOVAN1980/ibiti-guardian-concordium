// Dry run: shows what build_agent_card / build_agent_badge return. Nothing is signed or sent.
import { mcp } from '../src/mcp.js';
const owner = '3whdieGHx43KKRwQYbC5pAUdmWZ61B7yreNRU9i36MtdCvajR8'; // public registry admin, used only for shape
const out: any = await mcp('build_agent_card', {
  name: 'Dry Run Agent', description: 'shape test', agent_uri: 'https://example.com/agent.json',
  owner_account: owner, skills: [{ id: 'x', name: 'X', description: 'x', tags: ['t'] }],
});
console.log('card keys:', Object.keys(out));
console.log(JSON.stringify(out).slice(0, 1500));
