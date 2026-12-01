import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI
import WatchmanCore

/// A closed trade worth a moment of attention (the app's "peak": shown for a few seconds when it happens).
struct TradeEvent: Equatable {
  let symbol: String
  let pct: Double
  let reason: String
}

enum Appearance: String, CaseIterable, Identifiable {
  case system = "System"
  case light = "Light"
  case dark = "Dark"
  var id: String { rawValue }
  var colorScheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

enum ChartKind: String, CaseIterable, Identifiable {
  case line = "Line"
  case candles = "Candles"
  var id: String { rawValue }
}

enum TradeScope: String, CaseIterable, Identifiable {
  case session = "This session"
  case all = "All time"
  var id: String { rawValue }
}

enum TradeFilter: String, CaseIterable, Identifiable {
  case all = "All"
  case wins = "Wins"
  case losses = "Losses"
  var id: String { rawValue }
}

/// What the last finished run did (the app's "ending", shown once the bot has stopped).
struct SessionSummary: Equatable {
  let started: Date
  let ended: Date
  let stats: PeriodStats
  let best: TradeRow?
  let passed: Int
  let judged: Int
}

/// Everything the windows and the menu bar show, refreshed every two seconds, plus the actions behind the buttons.
@MainActor
@Observable
final class AppModel {
  static let shared = AppModel()

  let settings: AppSettings?

  private(set) var status: RunStatus?
  private(set) var state: BotState = .neverRun
  private(set) var open: [TradeRow] = []
  private(set) var recent: [TradeRow] = []
  private(set) var day = PeriodStats.none
  private(set) var week = PeriodStats.none
  private(set) var allTime = PeriodStats.none
  private(set) var exits: [ExitStat] = []
  private(set) var curve: [EquityPoint] = []
  private(set) var topUps: [TopUp] = []
  private(set) var ledgerPeak: Double?
  private(set) var startingSol: Double?
  private(set) var halt: String?
  private(set) var entriesPaused = false
  private(set) var logLines: [String] = []
  private(set) var ledgerProblem: String?
  private(set) var lastSession: SessionSummary?
  private(set) var event: TradeEvent?
  private(set) var working: String?
  private(set) var stopAskedAt: Date?
  private(set) var loaded = false
  /// A short note about the last action.
  var notice: String?
  var showLog = false
  /// View state that would be @State (a SwiftUI macro the command line tools can't expand) lives here instead.
  var hoveredTrade: Int?
  var hoveredDate: Date?
  var hoveredCandle: Int?
  var tradeFilter = TradeFilter.all
  /// nil means "this session if there is one, otherwise everything".
  var chosenRange: ChartRange?
  var chartKind = ChartKind.line
  var chosenScope: TradeScope?
  var showNewSession = false
  var newSessionBalance = "5"

  // The Phantom account for live trading, later (watch-only, plus an optional Keychain key that nothing uses yet).
  private(set) var liveWallet: LiveWalletInfo?
  private(set) var walletBalance: WalletBalance?
  private(set) var walletBalanceError: String?
  private(set) var hasSigningKey = false
  var walletAddressInput = ""
  var showKeySheet = false
  /// The pasted private key, only while the sheet is open. Cleared as soon as it is stored or the sheet closes.
  var keyInput = ""
  var keyAcknowledged = false
  private(set) var keyError: String?

  // Chart zoom: the share of the range on screen (1 = all of it), and where the view starts when zoomed.
  var chartZoom: Double = 1
  var pinchBase: Double = 1
  var scrollCandle: Int = 0
  var scrollDate: Date = .distantPast
  private(set) var lastRefresh: Date?
  private(set) var session = PeriodStats.none
  var appearance: Appearance {
    didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey) }
  }
  var followLog = true
  /// Whether the main window or the menu bar panel is on screen. Without either, refreshing every 10s is plenty.
  var windowVisible = false
  var panelVisible = false

  /// Stored (and so observed) so the Settings switches move as soon as they are clicked.
  private(set) var launchAtLogin = false
  var startBotWhenAppOpens: Bool {
    didSet { UserDefaults.standard.set(startBotWhenAppOpens, forKey: Self.startOnLaunchKey) }
  }

  /// Opens the main window. Set by the main window when it first appears (only views can open windows).
  var openMainWindow: (() -> Void)?

  private var spawnedGroup: pid_t?
  private var startedAt: Date?
  private var seenClosed: Set<Int64>?
  private var eventTask: Task<Void, Never>?
  private var refreshLoop: Task<Void, Never>?

  private static let startOnLaunchKey = "startBotWhenAppOpens"
  private static let appearanceKey = "appearance"

  init() {
    settings = AppSettings.load()
    startingSol = settings.flatMap { ConfigPeek.startingSol(projectDir: $0.projectDir) }
    liveWallet = settings.flatMap { LiveWalletInfo.load($0.dataDir.appendingPathComponent("wallet.json")) }
    startBotWhenAppOpens = UserDefaults.standard.bool(forKey: Self.startOnLaunchKey)
    appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: Self.appearanceKey) ?? "") ?? .system
    refresh()
    refreshLoop = Task { [weak self] in
      while !Task.isCancelled {
        let busy = self.map { $0.windowVisible || $0.panelVisible || $0.working != nil } ?? false
        try? await Task.sleep(for: .seconds(busy ? 2 : 10))
        self?.refresh()
      }
    }
  }

  /// Assigns only when the value changed, so SwiftUI redraws only what changed.
  private func update<T: Equatable>(_ key: ReferenceWritableKeyPath<AppModel, T>, _ value: T) {
    if self[keyPath: key] != value { self[keyPath: key] = value }
  }

  // MARK: derived

  var stopFile: URL? {
    if let s = status?.stopFile, !s.isEmpty { return URL(fileURLWithPath: s) }
    return settings?.defaultStopFile
  }

  var logFile: URL? {
    guard let f = status?.logFile, FileManager.default.fileExists(atPath: f) else { return nil }
    return URL(fileURLWithPath: f)
  }

  /// The running bot's own numbers. Once it has stopped, its last status can be out of date (a top-up or
  /// `npm run resume` since then changes the wallet), so the ledger is read instead.
  private var live: PaperStatus? { state.isRunning ? status?.paper : nil }

  /// Equity from the running bot (open positions at what they would sell for), otherwise realized equity.
  var equity: Double? { live?.equitySol ?? curve.last?.equity }
  var startSol: Double? { status?.paper?.startingSol ?? startingSol }
  /// The drawdown floor: the bot's own while it runs, otherwise the ledger's high-water mark times the floor's
  /// ratio (70% with the default 30% floor).
  var floor: Double? {
    if let f = live?.floorSol { return f }
    guard let peak = ledgerPeak else { return nil }
    let ratio = status?.paper.flatMap { p in p.floorSol.flatMap { f in p.peakSol.map { f / $0 } } } ?? 0.7
    return peak * ratio
  }

  /// What equity is measured against: the latest paper top-up, or the starting wallet. Same wording as the bot's.
  var baseline: (sol: Double, since: String)? {
    if let p = live, let sol = p.baselineSol, let since = p.baselineSince { return (sol, since) }
    if let t = topUps.last {
      let day = t.at.formatted(.iso8601.year().month().day())
      return (t.equityAfterSol, "the new session at \(Fmt.trim(t.equityAfterSol)) SOL on \(day)")
    }
    return startSol.map { ($0, "the \(Fmt.trim($0)) SOL start") }
  }

  /// When the current paper session began (the latest top-up), or nil if there has been none.
  var sessionStart: Date? { topUps.last?.at }
  var range: ChartRange { chosenRange ?? (sessionStart != nil ? .session : .all) }
  var scope: TradeScope { chosenScope ?? (sessionStart != nil ? .session : .all) }

  /// The equity curve for the chosen range, from its start to now.
  var rangeSeries: [EquityPoint] {
    EquitySeries.slice(curve, from: range.start(now: Date(), sessionStart: sessionStart), now: Date())
  }

  /// Trades in the chosen scope (this session or all time), newest first.
  var scopedTrades: [TradeRow] {
    guard scope == .session, let s = sessionStart else { return recent }
    return recent.filter { ($0.closedAt ?? .distantPast) >= s }
  }

  /// The SF Symbol in the menu bar.
  var menuIcon: String {
    switch state {
    case .running: return halt != nil ? "exclamationmark.triangle.fill" : entriesPaused ? "pause.circle" : "eye.fill"
    case .notResponding, .endedUnexpectedly: return "exclamationmark.triangle"
    case .stopped, .neverRun: return "eye.slash"
    }
  }

  var stoppingTooLong: Bool {
    guard let t = stopAskedAt, state.isRunning else { return false }
    return Date().timeIntervalSince(t) > 20
  }


  // MARK: refresh

  func refresh() {
    guard let settings else { return }
    let now = Date()
    update(\.status, StatusFile.load(settings.statusFile))
    update(\.state, BotState.of(status, now: now))
    update(\.entriesPaused, stopFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
    update(\.launchAtLogin, SMAppService.mainApp.status == .enabled)

    do {
      // A fresh read-only connection each time: the ledger's files change as the bot starts and stops.
      let r = try LedgerReader(path: settings.ledger.path)
      update(\.open, try r.openPositions())
      update(\.recent, try r.recentClosed(limit: 300))
      update(\.day, try r.stats(since: now.addingTimeInterval(-86_400)))
      update(\.week, try r.stats(since: now.addingTimeInterval(-7 * 86_400)))
      update(\.allTime, try r.stats())
      update(\.exits, try r.exitBreakdown())
      update(\.halt, try r.activeHalt())
      update(\.topUps, try r.topUps())
      if let start = sessionStart { update(\.session, try r.stats(since: start)) } else { update(\.session, PeriodStats.none) }
      update(\.ledgerPeak, try r.peakEquity())
      if let s = startSol { update(\.curve, EquityCurve.points(start: s, results: try r.closedResults(), topUps: topUps)) }
      if let st = status, st.state == "stopped", let ended = st.stopped {
        update(\.lastSession, SessionSummary(
          started: st.started, ended: ended, stats: try r.stats(since: st.started, until: ended),
          best: try r.best(since: st.started, until: ended), passed: st.scan?.passed ?? 0, judged: st.scan?.judged ?? 0))
      } else {
        update(\.lastSession, nil)
      }
      noticeNewlyClosed()
      update(\.ledgerProblem, nil)
    } catch {
      update(\.ledgerProblem, String(describing: error))
    }

    if showLog { update(\.logLines, logFile.map { LogTail.read($0) } ?? []) }

    if working == "Starting…" {
      if state.isRunning {
        working = nil
      } else if let t = startedAt, now.timeIntervalSince(t) > 30 {
        working = nil
        notice = "The bot did not start. The Activity page shows why."
      }
    }
    if working == "Stopping…", !state.isRunning {
      working = nil
      stopAskedAt = nil
      spawnedGroup = nil
    }
    update(\.loaded, true)
    lastRefresh = now
  }

  /// Reads everything again now (⌘R), rather than at the next scheduled refresh.
  func refreshNow() {
    refresh()
    loadWallet()
  }

  // MARK: chart zoom

  func zoomIn() { setZoom(chartZoom * 0.6) }
  func zoomOut() { setZoom(chartZoom / 0.6) }
  func fitChart() { setZoom(1) }
  func setZoom(_ z: Double) {
    chartZoom = min(1, max(0.04, z))
    pinchBase = chartZoom
  }

  // MARK: the Phantom account

  private var walletFile: URL? { settings?.dataDir.appendingPathComponent("wallet.json") }

  /// Which account is connected and whether its key is in the Keychain (no network, no key read).
  func loadWallet() {
    update(\.liveWallet, walletFile.flatMap(LiveWalletInfo.load))
    update(\.hasSigningKey, liveWallet.map { KeychainKey.exists(address: $0.address) } ?? false)
  }

  func connectWallet() async {
    guard let settings else { return }
    let address = walletAddressInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Base58.decode(address)?.count == 32 else {
      notice = "That isn't a Solana address. In Phantom, click the account name to copy its address."
      return
    }
    working = "Connecting…"
    let r = await BotControl.run(settings.npm, ["run", "wallet", "--", "connect", address], directory: settings.projectDir, environment: settings.environment())
    working = nil
    notice = BotControl.botOutput(r.output)
    if r.code == 0 { walletAddressInput = "" }
    loadWallet()
    if liveWallet != nil { await checkWalletBalance() }
  }

  func checkWalletBalance() async {
    guard let settings, liveWallet != nil else { return }
    let r = await BotControl.run(settings.npm, ["run", "wallet", "--", "balance", "--json"], directory: settings.projectDir, environment: settings.environment())
    let line = BotControl.botOutput(r.output).split(separator: "\n").last.map(String.init) ?? ""
    struct Reply: Decodable { var sol: Double?; var tokens: Int?; var checkedAt: Double?; var error: String? }
    let reply = try? JSONDecoder().decode(Reply.self, from: Data(line.utf8))
    if let sol = reply?.sol, let tokens = reply?.tokens, let at = reply?.checkedAt {
      walletBalance = WalletBalance(sol: sol, tokens: tokens, checkedAt: at)
      walletBalanceError = nil
    } else {
      walletBalanceError = reply?.error ?? "Could not read the balance."
    }
  }

  func disconnectWallet() async {
    guard let settings, let w = liveWallet else { return }
    guard confirm(
      "Disconnect \(w.short)?",
      hasSigningKey ? "Its signing key is removed from the Keychain too. The account itself, and anything in it, stays in Phantom." : "The account itself, and anything in it, stays in Phantom.",
      ok: "Disconnect")
    else { return }
    if hasSigningKey { try? KeychainKey.remove(address: w.address) }
    _ = await BotControl.run(settings.npm, ["run", "wallet", "--", "disconnect"], directory: settings.projectDir, environment: settings.environment())
    walletBalance = nil
    loadWallet()
    notice = "Disconnected the Phantom account."
  }

  /// Checks the pasted key against the connected address and stores it in the Keychain. The text is cleared either way.
  func storeSigningKey() {
    defer { keyInput = "" }
    guard let w = liveWallet, keyAcknowledged else { return }
    guard var secret = SigningKey.parse(keyInput) else {
      keyError = SigningKeyError.notAKey.description
      return
    }
    do {
      try KeychainKey.store(&secret, address: w.address)
      keyError = nil
      keyAcknowledged = false
      showKeySheet = false
      notice = "The signing key for \(w.short) is in your Mac's Keychain. Nothing uses it until live trading is built and you turn it on."
    } catch {
      keyError = String(describing: error)
    }
    loadWallet()
  }

  func cancelKeySheet() {
    keyInput = ""
    keyError = nil
    keyAcknowledged = false
    showKeySheet = false
  }

  func removeSigningKey() {
    guard let w = liveWallet, confirm(
      "Remove the signing key?",
      "It is deleted from this Mac's Keychain. The account and its funds stay in Phantom. You can add the key again later.",
      ok: "Remove Key")
    else { return }
    do {
      try KeychainKey.remove(address: w.address)
      notice = "Removed the signing key from the Keychain."
    } catch {
      notice = "Could not remove the key: \(error)"
    }
    loadWallet()
  }

  /// Starts a new paper session at the balance typed in: `npm run top-up -- --to X`, which keeps the trade history,
  /// records the change in the ledger and restarts the drawdown floor from the new balance. Only while stopped.
  func startNewSession() async {
    guard let settings else { return }
    guard !state.isRunning else {
      notice = "Stop the bot first. A new session starts between runs."
      return
    }
    let text = newSessionBalance.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
    guard let target = Double(text), target >= 0.1, target <= 1000 else {
      notice = "Enter a balance between 0.1 and 1000 SOL."
      return
    }
    working = "Starting a session…"
    let r = await BotControl.run(
      settings.npm, ["run", "top-up", "--", "--to", Fmt.trim(target)], directory: settings.projectDir,
      environment: settings.environment())
    working = nil
    showNewSession = false
    notice = r.code == 0 ? BotControl.botOutput(r.output) : "The new session was not started: \(BotControl.botOutput(r.output))"
    chosenRange = nil
    chosenScope = nil
    refresh()
  }

  /// A trade that closed since the last refresh gets its moment on screen.
  private func noticeNewlyClosed() {
    let ids = Set(recent.map(\.id))
    defer { seenClosed = ids }
    guard let seen = seenClosed, let newest = recent.first(where: { !seen.contains($0.id) }) else { return }
    withAnimation(.spring(duration: 0.5)) {
      event = TradeEvent(symbol: newest.symbol, pct: newest.pnlPct, reason: newest.exitReason ?? "closed")
    }
    eventTask?.cancel()
    eventTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(7))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.4)) { self?.event = nil }
    }
  }

  // MARK: actions

  /// Called once the app has finished launching.
  func appLaunched() {
    if startBotWhenAppOpens, !state.isRunning { start() }
  }

  func openDashboard() {
    openMainWindow?()
    NSApp.activate()
  }

  func start() {
    guard let settings, !state.isRunning, working == nil else { return }
    guard FileManager.default.isExecutableFile(atPath: settings.npm) else {
      notice = "npm was not found at \(settings.npm). Rebuild the app with npm run app."
      return
    }
    do {
      let log = try BotControl.newLogFile(in: settings.logsDir)
      BotControl.pruneLogs(in: settings.logsDir, keep: 30)
      spawnedGroup = try BotControl.spawn(.paper(settings, logFile: log))
      startedAt = Date()
      working = "Starting…"
      notice = nil
    } catch {
      notice = String(describing: error)
    }
  }

  func stop() {
    guard state.isRunning, let pid = status?.pid else { return }
    // interrupt() signals the pid only while it is still the bot. The process group is the one this app started.
    if BotControl.interrupt(pid) || spawnedGroup.map(BotControl.interruptGroup) == true {
      working = "Stopping…"
      stopAskedAt = Date()
      notice = nil
    } else {
      notice = "Could not reach the bot (process \(pid))."
    }
  }

  func forceStop() {
    guard confirm(
      "Force the bot to stop?",
      "It did not stop on its own. Open positions stay open and are closed at their last price minus 10% the next time the bot starts.",
      ok: "Force Stop")
    else { return }
    BotControl.forceKill(pid: status?.pid, group: spawnedGroup)
    working = nil
    stopAskedAt = nil
    notice = "The bot was forced to stop."
  }

  func setEntriesPaused(_ paused: Bool) {
    guard let stopFile else { return }
    do {
      try BotControl.setEntriesPaused(paused, stopFile: stopFile)
      entriesPaused = paused
      notice = paused ? "New entries paused. Open positions keep their exits." : "New entries allowed again."
    } catch {
      notice = "Could not change the STOP file: \(error.localizedDescription)"
    }
  }

  func resume() async {
    guard let settings, let halt else { return }
    let drawdown = halt.hasPrefix("DRAWDOWN")
    guard confirm(
      "Clear the halt and allow new trades?",
      "Halt: \(halt)" + (drawdown ? "\n\nThe high-water mark restarts from current equity, so the floor moves down with it." : ""),
      ok: "Clear Halt")
    else { return }
    working = "Resuming…"
    let r = await BotControl.run(settings.npm, ["run", "resume"], directory: settings.projectDir, environment: settings.environment())
    working = nil
    notice = r.code == 0 ? BotControl.botOutput(r.output) : "npm run resume failed: \(BotControl.botOutput(r.output))"
    refresh()
  }

  func setLaunchAtLogin(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      if SMAppService.mainApp.status == .requiresApproval {
        notice = "macOS wants you to allow The Watchman in System Settings, Login Items."
        SMAppService.openSystemSettingsLoginItems()
      }
    } catch {
      notice = "Could not change Open at login: \(error.localizedDescription)"
    }
    update(\.launchAtLogin, SMAppService.mainApp.status == .enabled)
  }

  /// Every way of quitting (the Quit button, ⌘Q, the Dock) comes through `shouldTerminate`.
  func quit() { NSApp.terminate(nil) }

  /// Asks what to do with a running bot. Logging out or shutting down never asks: the bot is stopped by macOS then.
  func shouldTerminate() -> NSApplication.TerminateReply {
    let quitReason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
    guard state.isRunning, quitReason == nil else { return .terminateNow }
    let a = NSAlert()
    a.messageText = "The bot is running."
    a.informativeText = "Quitting leaves the bot running in the background. Open The Watchman again to see it or stop it."
    a.addButton(withTitle: "Quit and Keep It Running")
    a.addButton(withTitle: "Stop the Bot and Quit")
    a.addButton(withTitle: "Cancel")
    NSApp.activate()
    switch a.runModal() {
    case .alertFirstButtonReturn:
      return .terminateNow
    case .alertSecondButtonReturn:
      stop()
      // Quit once the bot has stopped cleanly (its summary and Discord alert sent), or after 30s at most.
      Task { [weak self] in
        for _ in 0..<60 {
          try? await Task.sleep(for: .milliseconds(500))
          self?.refresh()
          if self?.state.isRunning != true { break }
        }
        NSApp.reply(toApplicationShouldTerminate: true)
      }
      return .terminateLater
    default:
      return .terminateCancel
    }
  }

  func revealProject() {
    if let settings { NSWorkspace.shared.activateFileViewerSelecting([settings.projectDir]) }
  }

  func revealLog() {
    if let logFile { NSWorkspace.shared.activateFileViewerSelecting([logFile]) }
  }

  private func confirm(_ title: String, _ text: String, ok: String) -> Bool {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    a.addButton(withTitle: ok)
    a.addButton(withTitle: "Cancel")
    NSApp.activate()
    return a.runModal() == .alertFirstButtonReturn
  }
}
