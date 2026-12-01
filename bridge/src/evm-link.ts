// Links the wallet's EVM address to the Guardian agent, so other chains can find the agent:
//   1. the wallet signs a short message; the bridge recovers the address's public key from it;
//   2. the wallet signs the CIS-8 canonical bytes (ethereum-personal-sign);
//   3. the owner account registers the key in the CIS-8 External Key Registry <12801,0> (the contract checks
//      the signature on chain) and sets it as the agent's external reference in the Agent Registry.
// Afterwards `agent_by_external_reference` (MCP) finds the Guardian agent from the EVM key alone.
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import path from 'node:path';
import { hashMessage, recoverPublicKey, recoverMessageAddress, getAddress, type Hex } from 'viem';
import { DATA_DIR, KEY_REGISTRY, explorerTx } from './config.js';
import { mcp, type BuildPayload } from './mcp.js';
import { submitBuild, type LoadedAccount } from './chain.js';

/** BNB Smart Chain: the wallet's main network. The same key controls the address on every EVM chain. */
export const EVM_NAMESPACE = 'eip155:56';
const KEY_TYPE = 'secp256k1-uncompressed';
const SCHEME = 'ethereum-personal-sign';
const FILE = path.join(DATA_DIR, 'evm-link.json');
const TTL = 10 * 60_000;

export interface EvmLink {
  address: string;
  namespace: string;
  publicKeyHex: string;
  registerTx: string;
  referenceTx: string;
  linkedAt: string;
}

const pending = new Map<string, { publicKeyHex: string; canonicalHex: string; at: number }>();

export function currentLink(): EvmLink | null {
  return existsSync(FILE) ? JSON.parse(readFileSync(FILE, 'utf8')) : null;
}

/** The message the wallet signs first, only to reveal its public key. */
export const keyMessage = (address: string, agentBadge: string) =>
  `IBITI Guardian: link wallet ${getAddress(address)} to its Concordium agent ${agentBadge}`;

/** personal_sign signatures may end in v = 0/1 or 27/28; the contract expects 27/28. */
function normalizeSig(sig: string): Hex {
  const s = sig.replace(/^0x/, '');
  if (!/^[0-9a-fA-F]{130}$/.test(s)) throw new Error('not a 65-byte signature');
  const v = parseInt(s.slice(128), 16);
  return `0x${s.slice(0, 128)}${(v < 27 ? v + 27 : v).toString(16).padStart(2, '0')}` as Hex;
}

/** Step 1: recover the public key and return the canonical bytes the wallet must sign. */
export async function prepare(address: string, signature: string, owner: LoadedAccount, agentBadge: string) {
  const sig = normalizeSig(signature);
  const message = keyMessage(address, agentBadge);
  const recovered = await recoverMessageAddress({ message, signature: sig });
  if (recovered.toLowerCase() !== address.toLowerCase()) throw new Error('the signature is not from this address');
  const publicKeyHex = (await recoverPublicKey({ hash: hashMessage(message), signature: sig })).slice(2); // 04 + X + Y
  const out: any = await mcp('build_cis8_canonical_bytes', {
    concordium_account: owner.address.address,
    external_namespace: EVM_NAMESPACE,
    external_key_namespace: EVM_NAMESPACE,
    external_key_type: KEY_TYPE,
    external_public_key_hex: publicKeyHex,
    proof_scheme: SCHEME,
  });
  const canonicalHex = String(out.bytes_hex ?? '');
  if (!/^[0-9a-f]+$/i.test(canonicalHex)) throw new Error('the registry did not return canonical bytes');
  const now = Date.now();
  for (const [k, v] of pending) if (now - v.at > TTL) pending.delete(k);
  pending.set(address.toLowerCase(), { publicKeyHex, canonicalHex, at: now });
  return { canonicalHex: `0x${canonicalHex}` };
}

/** Step 2: verify the proof locally, register the key (CIS-8) and set it on the agent. */
export async function complete(address: string, signature: string, owner: LoadedAccount, tokenId: string): Promise<EvmLink> {
  const p = pending.get(address.toLowerCase());
  if (!p || Date.now() - p.at > TTL) throw new Error('start the link again: the request expired');
  const sig = normalizeSig(signature);
  const signer = await recoverMessageAddress({ message: { raw: `0x${p.canonicalHex}` as Hex }, signature: sig });
  if (signer.toLowerCase() !== address.toLowerCase()) throw new Error('the proof is not signed by this address');
  pending.delete(address.toLowerCase());

  const key = { namespace: EVM_NAMESPACE, key_type: KEY_TYPE, public_key_hex: p.publicKeyHex };
  const reg = await mcp<BuildPayload>('build_cis8_register', {
    external_key: key,
    proof: { scheme: SCHEME, signature_hex: sig.slice(2) },
    metadata: [{ key: 'app', value: 'IBITI Guardian wallet' }],
    sender: owner.address.address,
  });
  const registerTx = await submitBuild(reg, owner);
  const ref = await mcp<BuildPayload>('build_set_external_reference', {
    token_id: tokenId,
    external_reference: {
      contract_address: { index: Number(KEY_REGISTRY.index), subindex: Number(KEY_REGISTRY.subindex) },
      kind: 'Cis8',
      key,
    },
    sender: owner.address.address,
  });
  const referenceTx = await submitBuild(ref, owner);
  const link: EvmLink = {
    address: getAddress(address),
    namespace: EVM_NAMESPACE,
    publicKeyHex: p.publicKeyHex,
    registerTx,
    referenceTx,
    linkedAt: new Date().toISOString(),
  };
  mkdirSync(DATA_DIR, { recursive: true });
  writeFileSync(FILE, JSON.stringify(link, null, 2) + '\n');
  return link;
}

export const linkUrls = (l: EvmLink) => ({ register: explorerTx(l.registerTx), reference: explorerTx(l.referenceTx) });
