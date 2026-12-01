import fs from "node:fs";
import path from "node:path";
import type { Config } from "./config";

/**
 * A small JSON file next to the ledger that says what the running bot is doing. The Mac app reads it every
 * couple of seconds. It holds counters and settings only: never a key, a URL with a key in it, or .env values.
 */
export const STATUS_VERSION = 1;

export interface ScanStatus {
  launches: number;
  skippedAtLaunch: number;
  droppedEarly: number;
  judged: number;
  passed: number;
  streamingCoins: number;
  dataMb: number;
  connections: number;
  openConnections: number;
  streamDrops: number;
  blindSec: number;
  backupUses: number;
  backupOpen: boolean;
  backupSec: number;
  backupCredits: number;
  rpcCalls: number;
  creditsToday: number;
  creditBudget: number;
  decodeErrors: number;
}

export interface PaperStatus {
  equitySol: number;
  startingSol: number;
  /** SOL added by paper top-ups (src/wallet.ts). */
  topUpsSol: number;
  /** What equity is measured against: the starting wallet, or equity right after the latest top-up. */
  baselineSol: number;
  /** "the 3.75 SOL start" or "the new session at 5 SOL on 2026-12-01". */
  baselineSince: string;
  openPositions: number;
  closed: number;
  wins: number;
  losses: number;
  realizedPnlSol: number;
  floorSol: number | null;
  peakSol: number | null;
  halt: string | null;
  enteredThisRun: number;
  exitsThisRun: number;
}

export interface Setting {
  group: string;
  label: string;
  value: string;
}

export interface RunStatus {
  version: number;
  kind: "scan" | "paper";
  state: "running" | "stopped";
  pid: number;
  startedAt: number;
  updatedAt: number;
  stoppedAt: number | null;
  mode: string;
  stopFile: string;
  stopFilePresent: boolean;
  logFile: string | null;
  scan: ScanStatus | null;
  paper: PaperStatus | null;
  settings: Setting[];
}

const dirOf = (dbPath: string) => path.dirname(path.resolve(dbPath));
export const statusFilePath = (dbPath: string) => path.join(dirOf(dbPath), "status.json");
export const lockFilePath = (dbPath: string) => path.join(dirOf(dbPath), "bot.lock");

export function readStatus(file: string): RunStatus | null {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8")) as RunStatus;
  } catch {
    return null;
  }
}

/** Write to a temporary file, then rename it over the old one, so a reader never sees half a file. */
export function writeJsonAtomic(file: string, data: unknown): void {
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(data, null, 2));
  fs.renameSync(tmp, file);
}

const pct = (n: number) => `${+(n * 100).toFixed(2)}%`;

/** The settings the app shows, read-only. Changes still go through config/config.json with the user's approval. */
export function settingsFor(cfg: Config): Setting[] {
  const s = (group: string, label: string, value: string | number | boolean): Setting => ({ group, label, value: String(value) });
  return [
    s("Mode", "Trading mode", `${cfg.mode} (live trading is blocked in code)`),
    s("Sizing and risk", "Position size", `${pct(cfg.sizing.positionPct)} of equity`),
    s("Sizing and risk", "Max open positions", cfg.sizing.maxOpenPositions),
    s("Sizing and risk", "Hard stop", `${pct(cfg.risk.hardStopLossPct)} below entry`),
    s("Sizing and risk", "Drawdown floor", `${pct(cfg.risk.maxDrawdownPct)} below the high-water mark`),
    s("Sizing and risk", "Daily loss halt", `${pct(cfg.risk.dailyLossHaltPct)} of start-of-day equity`),
    s("Sizing and risk", "Max round-trip cost", pct(cfg.risk.maxRoundTripCostPct)),
    s("Sizing and risk", "Loss pause", `${cfg.risk.consecutiveLossPause.losses} losses, ${cfg.risk.consecutiveLossPause.cooldownMinutes} min`),
    s("Exits", "Recover the stake at", `${cfg.exits.initialRecoveryMultiple}x entry (sell half)`),
    s("Exits", "Second target", `${cfg.exits.secondTargetMultiple}x the recovery price`),
    s("Exits", "Trailing stop", `${pct(cfg.exits.trailingStopPct)} below the peak`),
    s("Exits", "Time stop", `${cfg.exits.timeStopMinutes.snipe} min`),
    s("Exits", "Creator dump exit", `creator sold ${pct(cfg.exits.creatorDumpExitPct)} of their buys`),
    s("Entry gate", "Curve size", `${cfg.safety.minRealSol} to ${cfg.safety.maxRealSol} SOL`),
    s("Entry gate", "Top-10 holders", `at most ${pct(cfg.safety.top10HolderCapPct)}`),
    s("Entry gate", "Creator holds", `at most ${pct(cfg.safety.maxCreatorHoldPct)}`),
    s("Entry gate", "Creator sold", `at most ${pct(cfg.safety.maxCreatorSoldPct)}`),
    s("Entry gate", "Bundled buys", `at most ${pct(cfg.safety.maxBundledPct)}`),
    s("Entry gate", "Unique buyers", `at least ${cfg.safety.minUniqueBuyers}`),
    s("Entry gate", "Buy/sell ratio", `at least ${cfg.safety.minBuySellRatio}`),
    s("Timing", "Early check", `${cfg.scanner.earlyCheckSeconds}s`),
    s("Timing", "Judged at", `${cfg.scanner.observationSeconds}s`),
    s("Stream", "Free connections", cfg.scanner.streamConnections),
    s("Stream", "Helius backup", `after ${cfg.scanner.backupAfterSeconds}s down, up to ${cfg.scanner.backupDailyCredits.toLocaleString("en-US")} credits a day`),
    s("Stream", "Daily Helius budget", `${cfg.scanner.dailyCreditBudget.toLocaleString("en-US")} credits`),
  ];
}

/** Keeps status.json current for one run. Writing must never stop the bot, so errors are reported once and ignored. */
export class StatusWriter {
  private status: RunStatus;
  private warned = false;

  constructor(
    private readonly file: string,
    init: { kind: RunStatus["kind"]; cfg: Config; now: number },
    private readonly log: (m: string) => void = (m) => console.log(m),
  ) {
    const stopFile = path.resolve(init.cfg.paths.stopFile);
    this.status = {
      version: STATUS_VERSION,
      kind: init.kind,
      state: "running",
      pid: process.pid,
      startedAt: init.now,
      updatedAt: init.now,
      stoppedAt: null,
      mode: init.cfg.mode,
      stopFile,
      stopFilePresent: fs.existsSync(stopFile),
      logFile: process.env.WATCHMAN_LOG_FILE?.trim() || null,
      scan: null,
      paper: null,
      settings: settingsFor(init.cfg),
    };
  }

  get current(): RunStatus {
    return this.status;
  }

  update(now: number, parts: { scan?: ScanStatus | null; paper?: PaperStatus | null }): void {
    this.status = {
      ...this.status,
      ...parts,
      updatedAt: now,
      stopFilePresent: fs.existsSync(this.status.stopFile),
    };
    this.flush();
  }

  stopped(now: number, parts: { scan?: ScanStatus | null; paper?: PaperStatus | null } = {}): void {
    this.status = { ...this.status, ...parts, state: "stopped", updatedAt: now, stoppedAt: now };
    this.flush();
  }

  private flush(): void {
    try {
      writeJsonAtomic(this.file, this.status);
    } catch (e) {
      if (!this.warned) this.log(`status file could not be written (${(e as Error).message}); the bot keeps running`);
      this.warned = true;
    }
  }
}

export function isProcessAlive(pid: number): boolean {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return (e as NodeJS.ErrnoException).code === "EPERM"; // it exists but belongs to someone else
  }
}

export type LockResult = { ok: true; release: () => void } | { ok: false; pid: number; kind: string; message: string };

/**
 * One bot run per ledger. A second paper run would close the first one's open positions as "left open by an
 * earlier run", and both would write to the same ledger. The lock holds the owner's pid. It counts only while
 * that process is alive and the lock or the status file was touched in the last `freshMs` (so a reused pid after
 * a crash doesn't block forever).
 */
export function acquireRunLock(
  dbPath: string,
  kind: RunStatus["kind"],
  opts: {
    now?: number;
    freshMs?: number;
    isAlive?: (pid: number) => boolean;
    /** Tests only: runs after a lock is judged stale and before it is taken over, to simulate a race. */
    beforeTakeover?: () => void;
  } = {},
): LockResult {
  const lock = lockFilePath(dbPath);
  const now = opts.now ?? Date.now();
  const freshMs = opts.freshMs ?? 60_000;
  const alive = opts.isAlive ?? isProcessAlive;
  fs.mkdirSync(path.dirname(lock), { recursive: true });
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      const fd = fs.openSync(lock, "wx");
      fs.writeSync(fd, JSON.stringify({ pid: process.pid, kind, startedAt: now }));
      fs.closeSync(fd);
      return {
        ok: true,
        release: () => {
          try {
            const held = JSON.parse(fs.readFileSync(lock, "utf8")) as { pid: number };
            if (held.pid === process.pid) fs.unlinkSync(lock);
          } catch {
            /* already gone */
          }
        },
      };
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw e;
    }
    let held: { pid: number; kind: string; startedAt?: number } = { pid: 0, kind: "unknown" };
    let heldRaw = "";
    try {
      heldRaw = fs.readFileSync(lock, "utf8");
      held = JSON.parse(heldRaw) as typeof held;
    } catch {
      /* unreadable: treat as stale */
    }
    const status = readStatus(statusFilePath(dbPath));
    let touched = 0;
    try {
      touched = fs.statSync(lock).mtimeMs;
    } catch {
      /* gone meanwhile */
    }
    if (status && status.pid === held.pid && status.state === "running") touched = Math.max(touched, status.updatedAt);
    if (held.pid !== process.pid && alive(held.pid) && now - touched < freshMs) {
      return {
        ok: false,
        pid: held.pid,
        kind: held.kind,
        message:
          `Another bot run (${held.kind}, process ${held.pid}) is already using this ledger. ` +
          `Stop it first (Ctrl+C in its window, or Stop in the Mac app).`,
      };
    }
    // Left behind by a run that crashed. Take it over without a race: move it aside under a name of our own
    // (a rename is atomic), and check that what we moved is the stale lock we judged. If another run replaced
    // it in the meantime, we have just moved that run's fresh lock: put it back and step aside.
    opts.beforeTakeover?.();
    const aside = `${lock}.${process.pid}.stale`;
    try {
      fs.renameSync(lock, aside);
    } catch {
      continue; // someone else moved or removed it first: try again
    }
    let moved = "";
    try {
      moved = fs.readFileSync(aside, "utf8");
    } catch {
      /* gone: nothing to check */
    }
    if (moved === heldRaw) {
      fs.rmSync(aside, { force: true });
      continue;
    }
    try {
      fs.linkSync(aside, lock); // put the other run's lock back (fails only if a third run took it meanwhile)
    } catch {
      /* a lock is in place either way */
    }
    fs.rmSync(aside, { force: true });
    let other: { pid?: number; kind?: string } = {};
    try {
      other = JSON.parse(moved) as typeof other;
    } catch {
      /* unreadable */
    }
    return {
      ok: false,
      pid: other.pid ?? 0,
      kind: other.kind ?? "unknown",
      message: `Another bot run (${other.kind ?? "unknown"}, process ${other.pid ?? "?"}) has just started on this ledger. Stop it first.`,
    };
  }
  return { ok: false, pid: 0, kind: "unknown", message: "Could not take the run lock. Try again." };
}
