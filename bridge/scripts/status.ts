// Read-only check: the node, the hosted MCP server and the registry contract answer.
import { mcp } from '../src/mcp.js';
import { grpc } from '../src/chain.js';

const consensus: any = await grpc.getConsensusStatus();
console.log('node: last finalized block height', consensus.lastFinalizedBlockHeight?.toString());

const status = await mcp('network_status');
console.log('mcp network_status:', JSON.stringify(status).slice(0, 300));

const info = await mcp('contract_info');
console.log('mcp contract_info:', JSON.stringify(info).slice(0, 400));

const caps = await mcp('agent_registry_capabilities');
console.log('capabilities:', JSON.stringify(caps).slice(0, 400));
process.exit(0);
