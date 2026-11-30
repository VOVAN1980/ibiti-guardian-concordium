// Prints the registry's full verdict for a badge.
import { mcp } from '../src/mcp.js';
const badge = process.argv[2];
console.log(JSON.stringify(await mcp('check_badge', { id: badge }), null, 2));
