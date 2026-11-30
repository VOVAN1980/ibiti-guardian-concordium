// Hash-chained audit log of what the Guardian agent did. Each entry carries the hash of the
// previous one, so the head hash commits to the whole history. The head is anchored on
// Concordium with a RegisterData transaction (EU AI Act Art. 12 style record keeping):
// personal data stays off chain, only the hash goes on chain.
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { DATA_DIR, explorerTx } from './config.js';
import { registerData, type LoadedAccount } from './chain.js';
import { sha256Hex } from './registry.js';

const LOG = path.join(DATA_DIR, 'audit.jsonl');
const ANCHORS = path.join(DATA_DIR, 'anchors.json');

export interface AuditEntry {
  seq: number;
  ts: string;
  agent: string; // badge of the acting agent
  type: string; // e.g. badge_check, policy_decision, payment, payment_refused, owner_proof
  details: Record<string, unknown>;
  prev: string;
  hash: string;
}

export interface Anchor { seq: number; head: string; tx: string; url: string; ts: string }

export function entries(): AuditEntry[] {
  if (!existsSync(LOG)) return [];
  return readFileSync(LOG, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
}

export function anchors(): Anchor[] {
  return existsSync(ANCHORS) ? JSON.parse(readFileSync(ANCHORS, 'utf8')) : [];
}

const GENESIS = '0'.repeat(64);

/** Appends one entry; its hash covers the previous hash and the canonical entry body. */
export function record(agent: string, type: string, details: Record<string, unknown>): AuditEntry {
  mkdirSync(DATA_DIR, { recursive: true });
  const all = entries();
  const prev = all.length ? all[all.length - 1].hash : GENESIS;
  const body = { seq: all.length, ts: new Date().toISOString(), agent, type, details, prev };
  const entry: AuditEntry = { ...body, hash: sha256Hex(prev + JSON.stringify(body)) };
  appendFileSync(LOG, JSON.stringify(entry) + '\n');
  return entry;
}

/**
 * Recomputes the chain; returns the first broken sequence number, or -1 if intact.
 * Intact also means: entries are numbered 0, 1, 2, ... without gaps, and every anchor we put on
 * chain still matches the entry it anchored (a rewritten or cut history no longer verifies).
 */
export function verifyChain(): number {
  const all = entries();
  let prev = GENESIS;
  for (let i = 0; i < all.length; i++) {
    const e = all[i];
    const { hash, ...body } = e;
    if (e.seq !== i || e.prev !== prev || sha256Hex(prev + JSON.stringify(body)) !== hash) return i;
    prev = hash;
  }
  for (const a of anchors()) {
    if (all[a.seq]?.hash !== a.head) return a.seq;
  }
  return -1;
}

/** Anchors the current head on chain: "GUARDIAN-AUDIT/v1" + seq + head hash (< 256 bytes). */
export async function anchor(from: LoadedAccount): Promise<Anchor | null> {
  const all = entries();
  if (!all.length) return null;
  const head = all[all.length - 1];
  const done = anchors();
  if (done.length && done[done.length - 1].head === head.hash) return done[done.length - 1];
  const payload = Buffer.from(`GUARDIAN-AUDIT/v1|${head.seq}|${head.hash}`, 'utf8');
  const tx = await registerData(payload, from);
  const a: Anchor = { seq: head.seq, head: head.hash, tx, url: explorerTx(tx), ts: new Date().toISOString() };
  writeFileSync(ANCHORS, JSON.stringify([...done, a], null, 2) + '\n');
  return a;
}
