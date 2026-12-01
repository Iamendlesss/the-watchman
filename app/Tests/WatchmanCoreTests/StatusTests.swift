import Foundation
import Testing
@testable import WatchmanCore

private func sample() throws -> RunStatus {
  let url = try #require(Bundle.module.url(forResource: "status-sample", withExtension: "json", subdirectory: "Fixtures"))
  return try #require(StatusFile.load(url))
}

@Test func decodesTheBotsStatusFile() throws {
  let s = try sample()
  #expect(s.kind == "paper")
  #expect(s.state == "running")
  #expect(s.scan?.passed == 14)
  #expect(s.scan?.judged == 346)
  #expect(s.paper?.floorSol == 0.9512)
  #expect(s.paper?.halt == nil)
  #expect(s.settings.first?.label == "Trading mode")
  #expect(s.logFile == "/tmp/watchman-sample/data/logs/run.log")
}

@Test func derivedNumbers() throws {
  let s = try sample()
  #expect(abs(s.scan!.passRate! - 14.0 / 346.0) < 1e-12)
  #expect(abs(s.paper!.sinceStart - (1.177 / 5 - 1)) < 1e-12) // measured from the 5 SOL top-up in the sample
  #expect(abs(s.paper!.aboveFloor! - (1 - 0.9512 / 1.177)) < 1e-12)
  var empty = s.scan!
  empty.judged = 0
  #expect(empty.passRate == nil)
}

@Test func missingOrBrokenStatusFileReadsAsNothing() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  #expect(StatusFile.load(dir.appendingPathComponent("status.json")) == nil)
  try Data("{not json".utf8).write(to: dir.appendingPathComponent("status.json"))
  #expect(StatusFile.load(dir.appendingPathComponent("status.json")) == nil)
}

@Test func botStateFromTheStatus() throws {
  var s = try sample()
  let updated = s.updated
  let alive: (Int32) -> Bool = { _ in true }
  let dead: (Int32) -> Bool = { _ in false }

  #expect(BotState.of(nil, now: updated) == .neverRun)
  #expect(BotState.of(s, now: updated.addingTimeInterval(5), isBot: alive) == .running(since: s.started))
  #expect(BotState.of(s, now: updated.addingTimeInterval(60), isBot: alive) == .notResponding(lastUpdate: updated))
  #expect(BotState.of(s, now: updated.addingTimeInterval(5), isBot: dead) == .endedUnexpectedly(lastUpdate: updated))
  #expect(BotState.of(s, now: updated, isBot: alive).isRunning)

  s.state = "stopped"
  s.stoppedAt = s.updatedAt
  #expect(BotState.of(s, now: updated, isBot: alive) == .stopped(at: updated))
  #expect(!BotState.of(s, now: updated, isBot: alive).isRunning)
}

@Test func processLiveness() {
  #expect(processIsAlive(getpid()))
  #expect(!processIsAlive(0))
  #expect(!processIsAlive(-1))
}

@Test func tellsTheBotFromAnotherProgramWithItsPid() async throws {
  // A live process that is not the bot (this test runner), as after a restart hands the bot's old pid to another app.
  #expect(processIsAlive(getpid()))
  #expect(!processIsBot(getpid()))
  #expect(processArguments(getpid())?.isEmpty == false)
  #expect(!processIsBot(0))
  #expect(processArguments(999_999) == nil)

  // A process started like the bot: its arguments include src/cli.ts.
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/sh")
  p.arguments = ["-c", "sleep 5; true", "src/cli.ts", "paper"] // two commands, so sh stays itself instead of becoming sleep
  try p.run()
  defer { p.terminate() }
  try await Task.sleep(for: .milliseconds(200))
  #expect(processArguments(p.processIdentifier)?.contains("src/cli.ts") == true)
  #expect(processIsBot(p.processIdentifier))
  #expect(BotState.of(try sample(), now: try sample().updated, isBot: processIsBot) == .endedUnexpectedly(lastUpdate: try sample().updated)) // pid 4242 is not the bot
}

@Test func formatting() {
  #expect(Fmt.pct(0.123) == "+12.3%")
  #expect(Fmt.pct(-0.3406) == "-34.1%")
  #expect(Fmt.pct(-0.0004) == "0.0%")
  #expect(Fmt.pct(0.04, digits: 0, signed: false) == "4%")
  #expect(Fmt.sol(1.17699) == "1.1770 SOL")
  #expect(Fmt.signedSol(0.0125) == "+0.0125")
  #expect(Fmt.signedSol(-0.0125) == "-0.0125")
  #expect(Fmt.duration(38) == "38s")
  #expect(Fmt.duration(2700) == "45m")
  #expect(Fmt.duration(8040) == "2h 14m")
  #expect(Fmt.duration(200_000) == "2d 7h")
  #expect(Fmt.multiple(1.234) == "1.23x")
}
