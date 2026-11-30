// Client for Concordium's hosted Agent Registry MCP server (JSON-RPC 2.0 over POST).
// The server holds no keys: every build_* tool returns a payload we sign ourselves.
import { MCP_URL, NETWORK } from './config.js';

let nextId = 1;

export class McpError extends Error {}

/** Calls one MCP tool and returns its parsed result. Retries politely on rate limits. */
export async function mcp<T = any>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  const body = JSON.stringify({
    jsonrpc: '2.0',
    id: nextId++,
    method: 'tools/call',
    params: { name, arguments: { network: NETWORK, ...args } },
  });
  for (let attempt = 0; attempt < 5; attempt++) {
    const res = await fetch(MCP_URL, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body });
    if (res.status === 429) {
      const wait = Number(res.headers.get('retry-after') ?? '2');
      await new Promise((r) => setTimeout(r, Math.min(30, Math.max(1, wait)) * 1000));
      continue;
    }
    if (!res.ok) throw new McpError(`${name}: HTTP ${res.status} ${await res.text()}`);
    const json: any = await res.json();
    if (json.error) throw new McpError(`${name}: ${json.error.message ?? JSON.stringify(json.error)}`);
    const result = json.result;
    if (result?.isError) throw new McpError(`${name}: ${result.content?.[0]?.text ?? 'tool error'}`);
    const text: string | undefined = result?.content?.[0]?.text;
    if (text === undefined) return result as T;
    try {
      return JSON.parse(text) as T;
    } catch {
      return text as unknown as T;
    }
  }
  throw new McpError(`${name}: rate limited, gave up`);
}

/** The sign-ready shape every build_* tool returns. */
export interface BuildPayload {
  network: string;
  contract_address: { index: number | string; subindex: number | string };
  receive_name: string;
  parameter_json?: unknown;
  parameter_hex: string;
  suggested_energy: number;
  sender?: string;
}
