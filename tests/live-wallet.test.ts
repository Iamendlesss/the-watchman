import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { describe, expect, it } from "vitest";
import {
  base58Decode, connectLiveWallet, disconnectLiveWallet, fetchWalletBalance, isSolanaAddress, readLiveWallet, shortAddress, walletFilePath,
} from "../src/live-wallet";

// Public program addresses only: never a real person's wallet in this public repo.
const SYSTEM = "11111111111111111111111111111111";
const TOKEN = "TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA";
const tmpDb = () => path.join(fs.mkdtempSync(path.join(os.tmpdir(), "wallet-")), "ledger.sqlite");

describe("the Phantom account (watch-only)", () => {
  it("reads base58 the way Solana writes it", () => {
    expect(Array.from(base58Decode(SYSTEM)!)).toEqual(new Array(32).fill(0));
    expect(base58Decode(TOKEN)!.length).toBe(32);
    expect(base58Decode("0OIl")).toBeNull(); // characters base58 leaves out
    expect(base58Decode("")).toBeNull();
    expect(isSolanaAddress(TOKEN)).toBe(true);
    expect(isSolanaAddress(` ${TOKEN} `)).toBe(true);
    expect(isSolanaAddress("abc")).toBe(false);
    expect(isSolanaAddress(TOKEN + TOKEN)).toBe(false); // too long
    expect(shortAddress(TOKEN)).toBe("Tokenk…Q5DA");
  });

  it("keeps the address in a private file inside the data folder, and forgets it on disconnect", () => {
    const db = tmpDb();
    expect(readLiveWallet(db)).toBeNull();
    expect(connectLiveWallet(db, "not an address", 1)).toMatchObject({ ok: false });
    const r = connectLiveWallet(db, `  ${TOKEN}\n`, 1000);
    expect(r).toMatchObject({ ok: true, wallet: { address: TOKEN, connectedAt: 1000, label: "Phantom" } });
    expect(walletFilePath(db)).toBe(path.join(path.dirname(db), "wallet.json"));
    expect(fs.statSync(walletFilePath(db)).mode & 0o777).toBe(0o600);
    expect(readLiveWallet(db)?.address).toBe(TOKEN);
    expect(disconnectLiveWallet(db)).toBe(true);
    expect(readLiveWallet(db)).toBeNull();
    expect(disconnectLiveWallet(db)).toBe(false);
  });

  it("is ignored by git wherever the file lands", () => {
    for (const p of ["data/wallet.json", "wallet.json", "config/wallet.json"]) {
      expect(() => execFileSync("git", ["check-ignore", "-q", p])).not.toThrow();
    }
  });

  it("reads the real balance and token count over RPC, read-only", async () => {
    const calls: { method: string; params: unknown[] }[] = [];
    const fetchFn = (async (_url: unknown, init?: RequestInit) => {
      const m = JSON.parse(String(init!.body)) as { method: string; params: unknown[] };
      calls.push(m);
      const result =
        m.method === "getBalance"
          ? { value: 250_000_000 }
          : { value: [{ account: { data: { parsed: { info: { tokenAmount: { uiAmount: 12.5 } } } } } }, { account: { data: { parsed: { info: { tokenAmount: { uiAmount: 0 } } } } } }] };
      return new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result }), { status: 200 });
    }) as typeof fetch;
    const b = await fetchWalletBalance("http://rpc", TOKEN, fetchFn, 5);
    expect(b).toEqual({ sol: 0.25, tokens: 2, checkedAt: 5, rpcCalls: 3 }); // one non-empty account per token program
    expect(calls.map((c) => c.method)).toEqual(["getBalance", "getTokenAccountsByOwner", "getTokenAccountsByOwner"]);
    expect(calls.every((c) => !/send|sign|transfer/i.test(c.method))).toBe(true); // nothing that moves funds
  });

  it("reports RPC failures instead of a wrong balance", async () => {
    const bad = (async () => new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, error: { message: "rate limited" } }), { status: 200 })) as typeof fetch;
    await expect(fetchWalletBalance("http://rpc", TOKEN, bad)).rejects.toThrow(/getBalance failed: rate limited/);
    const down = (async () => new Response("", { status: 503 })) as typeof fetch;
    await expect(fetchWalletBalance("http://rpc", TOKEN, down)).rejects.toThrow(/HTTP 503/);
  });
});
