import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { parseConfig } from "../src/config";
import {
  StatusWriter,
  acquireRunLock,
  isProcessAlive,
  lockFilePath,
  readStatus,
  settingsFor,
  statusFilePath,
  writeJsonAtomic,
} from "../src/status";

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "status-"));

describe("status file for the Mac app", () => {
  it("lives next to the ledger and is written whole, with no temporary file left behind", () => {
    const dir = tmp();
    const dbPath = path.join(dir, "ledger.sqlite");
    expect(statusFilePath(dbPath)).toBe(path.join(dir, "status.json"));
    expect(lockFilePath(dbPath)).toBe(path.join(dir, "bot.lock"));
    writeJsonAtomic(statusFilePath(dbPath), { a: 1 });
    writeJsonAtomic(statusFilePath(dbPath), { a: 2 });
    expect(JSON.parse(fs.readFileSync(statusFilePath(dbPath), "utf8"))).toEqual({ a: 2 });
    expect(fs.readdirSync(dir)).toEqual(["status.json"]);
  });

  it("records the run, its updates and its stop", () => {
    const dir = tmp();
    const file = path.join(dir, "status.json");
    const stopFile = path.join(dir, "STOP");
    const cfg = parseConfig({ paths: { dbPath: path.join(dir, "l.sqlite"), stopFile } });
    const w = new StatusWriter(file, { kind: "paper", cfg, now: 1000 });
    w.update(2000, { paper: null, scan: null });
    let s = readStatus(file)!;
    expect(s).toMatchObject({ version: 1, kind: "paper", state: "running", pid: process.pid, startedAt: 1000, updatedAt: 2000, stoppedAt: null, mode: "paper", stopFile, stopFilePresent: false });
    fs.writeFileSync(stopFile, "");
    w.update(3000, {});
    expect(readStatus(file)!.stopFilePresent).toBe(true); // the app shows "new entries paused" from this
    w.stopped(4000);
    s = readStatus(file)!;
    expect(s).toMatchObject({ state: "stopped", stoppedAt: 4000, updatedAt: 4000 });
  });

  it("names the log file the app chose, and nothing secret", () => {
    const dir = tmp();
    process.env.WATCHMAN_LOG_FILE = path.join(dir, "run.log");
    process.env.HELIUS_API_KEY = "helius-secret-should-not-leak";
    try {
      const cfg = parseConfig({ paths: { dbPath: path.join(dir, "l.sqlite"), stopFile: "STOP" } });
      const w = new StatusWriter(path.join(dir, "status.json"), { kind: "scan", cfg, now: 1 });
      w.update(2, {});
      const raw = fs.readFileSync(path.join(dir, "status.json"), "utf8");
      expect(JSON.parse(raw).logFile).toBe(path.join(dir, "run.log"));
      expect(raw).not.toContain("helius-secret-should-not-leak");
      expect(raw).not.toMatch(/https?:\/\/|wss?:\/\/|api-key/);
    } finally {
      delete process.env.WATCHMAN_LOG_FILE;
    }
  });

  it("lists the settings in plain words, live mode shown as blocked", () => {
    const st = settingsFor(parseConfig({ safety: { minRealSol: 25, maxRealSol: 40 } }));
    const get = (label: string) => st.find((x) => x.label === label)?.value;
    expect(get("Trading mode")).toBe("paper (live trading is blocked in code)");
    expect(get("Curve size")).toBe("25 to 40 SOL");
    expect(get("Hard stop")).toBe("25% below entry");
    expect(get("Judged at")).toBe("180s");
  });

  it("keeps going if the file can't be written, and says so once", () => {
    const logs: string[] = [];
    const cfg = parseConfig({});
    const w = new StatusWriter("/nonexistent-dir/status.json", { kind: "scan", cfg, now: 1 }, (m) => logs.push(m));
    w.update(2, {});
    w.update(3, {});
    expect(logs).toHaveLength(1);
    expect(logs[0]).toMatch(/the bot keeps running/);
  });
});

describe("one bot run per ledger", () => {
  const holdLock = (dbPath: string, pid: number, ageMs = 0) => {
    fs.writeFileSync(lockFilePath(dbPath), JSON.stringify({ pid, kind: "paper", startedAt: 0 }));
    const t = (Date.now() - ageMs) / 1000;
    fs.utimesSync(lockFilePath(dbPath), t, t);
  };

  it("takes the lock, refuses a second run while the first is alive, and releases it", () => {
    const dbPath = path.join(tmp(), "ledger.sqlite");
    const a = acquireRunLock(dbPath, "paper");
    expect(a.ok).toBe(true);
    expect(JSON.parse(fs.readFileSync(lockFilePath(dbPath), "utf8")).pid).toBe(process.pid);
    if (a.ok) a.release();
    expect(fs.existsSync(lockFilePath(dbPath))).toBe(false);

    holdLock(dbPath, 424242);
    const b = acquireRunLock(dbPath, "scan", { isAlive: () => true });
    expect(b.ok).toBe(false);
    if (!b.ok) {
      expect(b.pid).toBe(424242);
      expect(b.message).toMatch(/Another bot run \(paper, process 424242\) is already using this ledger/);
    }
    expect(JSON.parse(fs.readFileSync(lockFilePath(dbPath), "utf8")).pid).toBe(424242); // untouched
  });

  it("takes over a lock left by a run that crashed", () => {
    const dbPath = path.join(tmp(), "ledger.sqlite");
    holdLock(dbPath, 424242);
    const r = acquireRunLock(dbPath, "paper", { isAlive: () => false });
    expect(r.ok).toBe(true);
    expect(JSON.parse(fs.readFileSync(lockFilePath(dbPath), "utf8")).pid).toBe(process.pid);
  });

  it("takes over a stale lock whose pid now belongs to another program, but not while that run's status is fresh", () => {
    const dbPath = path.join(tmp(), "ledger.sqlite");
    holdLock(dbPath, 424242, 5 * 60_000);
    writeJsonAtomic(statusFilePath(dbPath), { pid: 424242, state: "running", updatedAt: Date.now() - 1000 });
    expect(acquireRunLock(dbPath, "paper", { isAlive: () => true }).ok).toBe(false); // it wrote its status a second ago

    writeJsonAtomic(statusFilePath(dbPath), { pid: 424242, state: "running", updatedAt: Date.now() - 5 * 60_000 });
    expect(acquireRunLock(dbPath, "paper", { isAlive: () => true }).ok).toBe(true);
  });

  it("doesn't let two runs both take over a stale lock", () => {
    const dbPath = path.join(tmp(), "ledger.sqlite");
    holdLock(dbPath, 424242); // a crashed run's lock
    // Between our "it's stale" check and the takeover, another run takes the stale lock over and writes its own.
    const raced = acquireRunLock(dbPath, "scan", {
      isAlive: (pid) => pid !== 424242,
      beforeTakeover: () => {
        fs.writeFileSync(lockFilePath(dbPath), JSON.stringify({ pid: 515151, kind: "paper", startedAt: 1 }));
      },
    });
    expect(raced.ok).toBe(false);
    if (!raced.ok) expect(raced.message).toMatch(/process 515151\) has just started/);
    expect(JSON.parse(fs.readFileSync(lockFilePath(dbPath), "utf8")).pid).toBe(515151); // its lock is back in place
    expect(fs.readdirSync(path.dirname(dbPath)).filter((f) => f.includes("stale"))).toEqual([]);
  });

  it("never removes a lock that another run holds", () => {
    const dbPath = path.join(tmp(), "ledger.sqlite");
    const a = acquireRunLock(dbPath, "paper");
    holdLock(dbPath, 424242); // replaced underneath us
    if (a.ok) a.release();
    expect(fs.existsSync(lockFilePath(dbPath))).toBe(true);
  });

  it("knows a live process from a gone one", () => {
    expect(isProcessAlive(process.pid)).toBe(true);
    expect(isProcessAlive(0)).toBe(false);
    expect(isProcessAlive(-5)).toBe(false);
  });
});
