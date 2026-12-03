// Concordium node access, local account keys and signing of MCP build payloads.
import { readFileSync, existsSync, readdirSync } from 'node:fs';
import path from 'node:path';
import {
  AccountAddress,
  CcdAmount,
  ContractAddress,
  DataBlob,
  Energy,
  Parameter,
  ReceiveName,
  Transaction,
  TransactionExpiry,
  TransactionHash,
  buildAccountSigner,
  parseWallet,
} from '@concordium/web-sdk';
import { ConcordiumGRPCNodeClient, credentials } from '@concordium/web-sdk/nodejs';
import { GRPC_HOST, GRPC_PORT, KEYS_DIR, WALLET_PROXY, explorerTx } from './config.js';
import type { BuildPayload } from './mcp.js';

export const grpc = new ConcordiumGRPCNodeClient(GRPC_HOST, GRPC_PORT, credentials.createSsl());

/** Roles the bridge signs for. Each maps to one Browser Wallet key export. */
export type Role = 'owner' | 'agent' | 'sponsor' | 'oracle';

export interface LoadedAccount {
  role: Role;
  address: AccountAddress.Type;
  signer: ReturnType<typeof buildAccountSigner>;
  /** Hex ed25519 sign key of credential 0, key 0 (needed by x402 signers). */
  signKeyHex: string;
}

/** Finds `<role>*.export` in the keys folder. */
function exportFileFor(role: Role): string {
  if (!existsSync(KEYS_DIR)) throw new Error(`Keys folder missing: ${KEYS_DIR}`);
  const file = readdirSync(KEYS_DIR).find((f) => f.toLowerCase().startsWith(role) && f.endsWith('.export'));
  if (!file) throw new Error(`No key export for "${role}" in ${KEYS_DIR} (expected ${role}*.export)`);
  return path.join(KEYS_DIR, file);
}

export function loadAccount(role: Role): LoadedAccount {
  const wallet = parseWallet(readFileSync(exportFileFor(role), 'utf8'));
  const keys: any = (wallet as any).value.accountKeys.keys;
  const signKeyHex: string = keys['0'].keys['0'].signKey;
  return {
    role,
    address: AccountAddress.fromBase58((wallet as any).value.address),
    signer: buildAccountSigner(wallet),
    signKeyHex,
  };
}

const expiry = () => TransactionExpiry.futureMinutes(5);

/** The public testnet node drops idle connections; the first call after a pause then fails. */
function transient(e: unknown): boolean {
  const code = (e as any)?.code;
  const text = String((e as any)?.message ?? e);
  return code === 'UNAVAILABLE' || code === 'DEADLINE_EXCEEDED' || /ECONNRESET|UNAVAILABLE|socket hang up/i.test(text);
}

/** Retries a READ (or an idempotent wait) on transient node errors. Never used for sending. */
export async function rpcRetry<T>(fn: () => Promise<T>, attempts = 3): Promise<T> {
  for (let i = 1; ; i++) {
    try {
      return await fn();
    } catch (e) {
      if (i >= attempts || !transient(e)) throw e;
      await new Promise((r) => setTimeout(r, 400 * i));
    }
  }
}

async function nonceOf(address: AccountAddress.Type) {
  return (await rpcRetry(() => grpc.getNextAccountNonce(address))).nonce;
}

/** Signs and submits a contract update built by the MCP server; waits for finalization. */
export async function submitBuild(build: BuildPayload, from: LoadedAccount): Promise<string> {
  const tx = Transaction.updateContract(
    {
      amount: CcdAmount.zero(),
      address: ContractAddress.create(BigInt(build.contract_address.index), BigInt(build.contract_address.subindex)),
      receiveName: ReceiveName.fromString(build.receive_name),
      message: Parameter.fromHexString(build.parameter_hex),
    },
    Energy.create(BigInt(build.suggested_energy)),
  )
    .addMetadata({ sender: from.address, nonce: await nonceOf(from.address), expiry: expiry() })
    .build();
  return finalize(await grpc.sendTransaction(await Transaction.signAndFinalize(tx, from.signer)));
}

/** Anchors up to 256 bytes (an audit-log hash) on chain with a RegisterData transaction. */
export async function registerData(bytes: Uint8Array, from: LoadedAccount): Promise<string> {
  if (bytes.length > 256) throw new Error('RegisterData holds at most 256 bytes');
  const tx = Transaction.registerData({ data: new DataBlob(toArrayBuffer(bytes)) } as any)
    .addMetadata({ sender: from.address, nonce: await nonceOf(from.address), expiry: expiry() })
    .build();
  return finalize(await grpc.sendTransaction(await Transaction.signAndFinalize(tx, from.signer)));
}

/** A standalone ArrayBuffer holding exactly these bytes. */
export const toArrayBuffer = (b: Uint8Array): ArrayBuffer => b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer;

async function finalize(hash: TransactionHash.Type): Promise<string> {
  const outcome: any = await rpcRetry(() => grpc.waitForTransactionFinalization(hash));
  const summary = outcome?.summary;
  const hex = TransactionHash.toHexString(hash);
  if (summary?.transactionType === 'failed' || summary?.rejectReason) {
    throw new Error(`Transaction rejected: ${JSON.stringify(summary.rejectReason ?? summary)} (${explorerTx(hex)})`);
  }
  return hex;
}

/** Testnet faucet: 20,000 CCD, once per account, only for accounts with no incoming transfers. */
export async function requestTestCcd(address: string): Promise<number> {
  const res = await fetch(`${WALLET_PROXY}/v0/testnetGTUDrop/${address}`, { method: 'PUT' });
  return res.status;
}

export async function balanceOf(address: AccountAddress.Type): Promise<bigint> {
  const info: any = await rpcRetry(() => grpc.getAccountInfo(address));
  return BigInt(info.accountAmount?.microCcdAmount ?? info.accountAmount?.value ?? 0);
}

/** Balance of a protocol-level token (e.g. EUDemo) in its smallest units; 0 when the account holds none. */
export async function tokenBalanceOf(address: AccountAddress.Type, tokenId: string): Promise<bigint> {
  const info: any = await rpcRetry(() => grpc.getAccountInfo(address));
  const t = (info.accountTokens ?? []).find((x: any) => String(x.id) === tokenId);
  return t ? BigInt(String(t.state?.balance?.value ?? '0')) : 0n;
}
