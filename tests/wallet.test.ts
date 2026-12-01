import { describe, expect, it } from "vitest";
import { parseConfig } from "../src/config";
import { Ledger } from "../src/ledger";
import * as m from "../src/alerts/messages";
import { topUp, walletBaseline } from "../src/wallet";

const cfg = parseConfig({ wallet: { startingSol: 3.75 } });
const T = Date.parse("2026-12-01T10:00:00Z");
describe("paper top-ups", () => {
  it("adds SOL to cash and equity without touching the trade history", () => {
    const l = new Ledger(":memory:");
    expect(l.equitySol(3.75)).toBeCloseTo(3.75, 9);
    l.addTopUp(T, 1.25, 5, "test");
    expect(l.cashSol(3.75)).toBeCloseTo(5, 9);
    expect(l.equitySol(3.75)).toBeCloseTo(5, 9);
    expect(l.summary().closedPositions).toBe(0);
    expect(l.topUpsSol()).toBeCloseTo(1.25, 9);
    expect(l.topUpsSol(T)).toBe(0); // only those after a time
    expect(l.lastTopUp()).toEqual({ ts: T, amountSol: 1.25, equityAfterSol: 5 });
  });

  it("tops up to a target, restarts the high-water mark there, and refuses what makes no sense", () => {
    const l = new Ledger(":memory:");
    l.addTopUp(T - 10, -2.6145, 1.1355, "fake a wallet that has fallen to 1.1355 SOL"); // stands in for losing trades
    l.resetPeakEquity(1.3589, T - 10);
    const r = topUp(l, cfg, { to: 5 }, T);
    expect(r.ok).toBe(true);
    if (r.ok) {
      expect(r.amountSol).toBeCloseTo(3.8645, 9);
      expect(r.equityAfterSol).toBeCloseTo(5, 9);
      expect(r.floorSol).toBeCloseTo(3.5, 9); // 30% below the new mark
    }
    expect(l.equitySol(3.75)).toBeCloseTo(5, 9);
    expect(l.getPeakEquity()!.peakSol).toBeCloseTo(5, 9);

    expect(topUp(l, cfg, { to: 5 }, T + 1)).toMatchObject({ ok: false, message: expect.stringMatching(/already 5\.0000 SOL/) });
    expect(topUp(l, cfg, { to: 0.05 }, T + 1)).toMatchObject({ ok: false, message: expect.stringMatching(/at least 0\.1 SOL/) });
    expect(topUp(l, cfg, { amount: -1 }, T + 1)).toMatchObject({ ok: false });
    expect(topUp(l, cfg, { amount: 5000 }, T + 1)).toMatchObject({ ok: false, message: expect.stringMatching(/1000 SOL/) });
    expect(topUp(l, cfg, { amount: 1 }, T + 2)).toMatchObject({ ok: true, amountSol: 1 });
    // After a good run, a new session can also start lower: SOL comes off the paper wallet.
    const down = topUp(l, cfg, { to: 5 }, T + 3);
    expect(down).toMatchObject({ ok: true, amountSol: -1, equityAfterSol: 5 });
    expect(l.equitySol(3.75)).toBeCloseTo(5, 9);
  });

  it("won't top up to a target while positions are open, because they can't be valued offline", () => {
    const l = new Ledger(":memory:");
    l.openPosition({ mint: "M", symbol: "OPEN", strategy: "snipe", ts: T - 1000, fill: { side: "buy", tokens: 100, priceSol: 0.001, solAmount: 0.1, feesSol: 0.001, rentSol: 0.002, slippagePct: 0.01 } });
    expect(l.getOpenPositions()).toHaveLength(1);
    expect(topUp(l, cfg, { to: 5 }, T)).toMatchObject({ ok: false, message: expect.stringMatching(/1 position\(s\) are open/) });
  });

  it("doesn't count a top-up as the day's gain for the daily loss halt", () => {
    const l = new Ledger(":memory:");
    expect(l.startOfDayEquity("2026-12-01", 1.1355, T)).toBeCloseTo(1.1355, 9); // the day's first reading
    l.addTopUp(T + 60_000, 3.8645, 5, "later that day");
    expect(l.startOfDayEquity("2026-12-01", 5, T + 120_000)).toBeCloseTo(5, 9);
  });

  it("measures equity from the latest top-up in alerts and reports", () => {
    const l = new Ledger(":memory:");
    expect(walletBaseline(l, 3.75)).toEqual({ sol: 3.75, since: "the 3.75 SOL start" });
    expect(m.stopped({ ranMs: 60_000, opened: 0, closed: 0, equity: 3.5, base: walletBaseline(l, 3.75) })).toContain(
      "Equity 3.5000 SOL (-6.7% since the 3.75 SOL start).",
    );
    l.addTopUp(T, 3.8645, 5, "top-up");
    expect(walletBaseline(l, 3.75)).toEqual({ sol: 5, since: "the new session at 5 SOL on 2026-12-01" });
    expect(m.started(cfg, 5.25, 0, 5, null, walletBaseline(l, 3.75))).toContain("Equity 5.2500 SOL (+5.0% since the new session at 5 SOL on 2026-12-01).");
  });
});
