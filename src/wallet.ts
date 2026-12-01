import type { Config } from "./config";
import type { Ledger } from "./ledger";

/**
 * New paper sessions: the paper wallet is set to a new balance between sessions (SOL added, or taken off after a
 * good run), recorded in the ledger's `top_ups` table so the trade history stays exactly as it was. Results stay in
 * percent of cost, so they are unaffected.
 */

/** What equity is measured against in alerts, reports and the app: the start, or the latest top-up. */
export interface Baseline {
  sol: number;
  /** Ends the phrase "... +2.1% since ...", e.g. "the 3.75 SOL start" or "the new session at 5 SOL on 2026-12-01". */
  since: string;
}

const tidy = (n: number) => `${+n.toFixed(4)}`;

export function walletBaseline(ledger: Ledger, startingSol: number): Baseline {
  const t = ledger.lastTopUp();
  if (!t) return { sol: startingSol, since: `the ${startingSol} SOL start` };
  return { sol: t.equityAfterSol, since: `the new session at ${tidy(t.equityAfterSol)} SOL on ${new Date(t.ts).toISOString().slice(0, 10)}` };
}

export type TopUpResult =
  | { ok: true; amountSol: number; equityBeforeSol: number; equityAfterSol: number; floorSol: number }
  | { ok: false; message: string };

/**
 * Starts a new paper session: sets equity to `to` (adding SOL, or taking it off), or adds a set `amount`. The
 * high-water mark restarts from the new equity, so the drawdown floor is measured from the new balance. Run it
 * between sessions (the CLI holds the run lock while it does), never during one.
 */
export function topUp(ledger: Ledger, cfg: Config, req: { to?: number; amount?: number }, nowMs: number): TopUpResult {
  if (cfg.mode !== "paper") return { ok: false, message: "Top-ups are for the paper wallet only." };
  const open = ledger.getOpenPositions().length;
  if (req.to !== undefined && open > 0) {
    return { ok: false, message: `${open} position(s) are open, so equity can't be valued exactly. Close them first (start and stop the bot), or give an amount.` };
  }
  const before = ledger.equitySol(cfg.wallet.startingSol);
  if (req.to !== undefined && !(req.to >= 0.1)) return { ok: false, message: "A session needs at least 0.1 SOL." };
  if (req.amount !== undefined && !(req.amount > 0)) return { ok: false, message: "Give a positive amount." };
  const amount = req.to !== undefined ? req.to - before : (req.amount ?? NaN);
  if (!Number.isFinite(amount) || Math.abs(amount) < 1e-9) {
    return { ok: false, message: `Equity is already ${before.toFixed(4)} SOL.` };
  }
  if (Math.abs(amount) > 1000) return { ok: false, message: "That is more than 1000 SOL. Paper wallets stay small so results look like the real thing." };
  const after = before + amount;
  ledger.addTopUp(nowMs, amount, after, req.to !== undefined ? `new session at ${req.to} SOL` : `top-up of ${amount} SOL`);
  ledger.resetPeakEquity(after, nowMs);
  return { ok: true, amountSol: amount, equityBeforeSol: before, equityAfterSol: after, floorSol: after * (1 - cfg.risk.maxDrawdownPct) };
}
