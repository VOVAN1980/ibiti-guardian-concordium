// Plain ed25519 signatures over raw bytes (no account-message prefix).
import { getSignature } from '@concordium/web-sdk';
import { toArrayBuffer } from './chain.js';

export const ed25519 = {
  /** Returns the hex signature of `message` made with the hex private key. */
  async sign(message: Uint8Array, privateKeyHex: string): Promise<string> {
    return (await getSignature(toArrayBuffer(message), privateKeyHex)).toString('hex');
  },
};
