import fs from "node:fs";
import path from "node:path";
import { writeJsonAtomic } from "./status";

/**
 * The Phantom account the bot will trade from once live trading exists (Phase 5). For now it is watch-only: a
 * public address, used to show the real balance. No key is read here. The signing key, if the user adds one, is
 * kept by the Mac app in the macOS Keychain, never in a file.
 *
 * The address is personal (it links the wallet to its owner), so it lives only in `data/wallet.json`, inside the
 * private, git-ignored data folder. It is never written to config.json (which is in the public repo), status.json,
 * logs or Discord.
 */

const ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

/** Base58 (Bitcoin alphabet, as Solana uses) to bytes, or null if the text isn't base58. */
export function base58Decode(text: string): Uint8Array | null {
  if (!text || /[^1-9A-HJ-NP-Za-km-z]/.test(text)) return null;
  let n = 0n;
  for (const ch of text) n = n * 58n + BigInt(ALPHABET.indexOf(ch));
  const bytes: number[] = [];
  while (n > 0n) {
    bytes.push(Number(n % 256n));
    n /= 256n;
  }
  for (const ch of text) {
    if (ch !== "1") break;
    bytes.push(0); // each leading "1" is a leading zero byte
  }
  return Uint8Array.from(bytes.reverse());
}

/** A Solana public address: base58 that decodes to exactly 32 bytes. */
export const isSolanaAddress = (text: string): boolean => base58Decode(text.trim())?.length === 32;

/** "7xKXtg…9fQa": enough to recognise, without printing the whole address. */
export const shortAddress = (a: string) => (a.length > 12 ? `${a.slice(0, 6)}…${a.slice(-4)}` : a);

export interface LiveWallet {
  address: string;
  connectedAt: number;
  label: string;
}

export const walletFilePath = (dbPath: string) => path.join(path.dirname(path.resolve(dbPath)), "wallet.json");

export function readLiveWallet(dbPath: string): LiveWallet | null {
  try {
    const w = JSON.parse(fs.readFileSync(walletFilePath(dbPath), "utf8")) as LiveWallet;
    return isSolanaAddress(w.address) ? w : null;
  } catch {
    return null;
  }
}

export function connectLiveWallet(dbPath: string, address: string, now: number): { ok: true; wallet: LiveWallet } | { ok: false; message: string } {
  const a = address.trim();
  if (!isSolanaAddress(a)) return { ok: false, message: "That isn't a Solana address. In Phantom, click the account name to copy its address." };
  const file = walletFilePath(dbPath);
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const wallet: LiveWallet = { address: a, connectedAt: now, label: "Phantom" };
  writeJsonAtomic(file, wallet);
  fs.chmodSync(file, 0o600); // private to this user, like .env
  return { ok: true, wallet };
}

export function disconnectLiveWallet(dbPath: string): boolean {
  try {
    fs.unlinkSync(walletFilePath(dbPath));
    return true;
  } catch {
    return false;
  }
}

export interface WalletBalance {
  sol: number;
  /** Token accounts holding a non-zero balance (SPL Token and Token-2022). */
  tokens: number;
  checkedAt: number;
  /** RPC calls made, for the credit count. */
  rpcCalls: number;
}

const TOKEN_PROGRAMS = ["TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA", "TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb"];

/** The wallet's SOL balance and how many tokens it holds, read over RPC. Read-only. */
export async function fetchWalletBalance(rpcUrl: string, address: string, fetchFn: typeof fetch = fetch, now = Date.now()): Promise<WalletBalance> {
  let calls = 0;
  const rpc = async (method: string, params: unknown[]) => {
    calls++;
    const res = await fetchFn(rpcUrl, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: calls, method, params }),
      signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) throw new Error(`RPC ${method} failed with HTTP ${res.status}`);
    const body = (await res.json()) as { result?: unknown; error?: { message?: string } };
    if (body.error) throw new Error(`RPC ${method} failed: ${body.error.message ?? "unknown error"}`);
    return body.result;
  };
  const bal = (await rpc("getBalance", [address])) as { value?: number };
  if (typeof bal?.value !== "number") throw new Error("RPC getBalance returned no balance");
  let tokens = 0;
  for (const programId of TOKEN_PROGRAMS) {
    const r = (await rpc("getTokenAccountsByOwner", [address, { programId }, { encoding: "jsonParsed" }])) as {
      value?: { account?: { data?: { parsed?: { info?: { tokenAmount?: { uiAmount?: number | null } } } } } }[];
    };
    tokens += (r?.value ?? []).filter((a) => (a.account?.data?.parsed?.info?.tokenAmount?.uiAmount ?? 0) > 0).length;
  }
  return { sol: bal.value / 1e9, tokens, checkedAt: now, rpcCalls: calls };
}
