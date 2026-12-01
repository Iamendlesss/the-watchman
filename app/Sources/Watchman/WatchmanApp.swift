import AppKit
import SwiftUI
import WatchmanCore

@main
struct WatchmanApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  // One model for the whole app. (Not @State: that is a SwiftUI macro, and Apple's command line tools don't
  // include SwiftUI's macro plugin, only Xcode does.)
  private let model = AppModel.shared

  init() {
    // `Watchman --snapshot <folder>` saves pictures of the screens, then quits (to check the layout).
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
      saveSnapshots(model: model, to: URL(fileURLWithPath: args[i + 1], isDirectory: true))
      exit(0)
    }
  }

  var body: some Scene {
    // The main window opens when the app opens; closing it keeps the app in the menu bar.
    Window("The Watchman", id: "main") {
      MainWindow(model: model)
    }
    .defaultSize(width: 1180, height: 800)
    .windowResizability(.contentMinSize)
    .windowStyle(.hiddenTitleBar)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("New Session…") { model.showNewSession = true; model.openDashboard() }
          .keyboardShortcut("n", modifiers: [.command, .shift])
      }
      CommandGroup(after: .toolbar) {
        Button("Zoom In on Chart") { model.zoomIn() }.keyboardShortcut("=", modifiers: [.command])
        Button("Zoom Out on Chart") { model.zoomOut() }.keyboardShortcut("-", modifiers: [.command])
        Button("Fit Chart") { model.fitChart() }.keyboardShortcut("0", modifiers: [.command])
      }
      CommandMenu("Bot") {
        Button("Refresh") { model.refreshNow() }
          .keyboardShortcut("r", modifiers: [.command])
        Divider()
        // No shortcut: starting or stopping a trading session is a deliberate click.
        Button(model.state.isRunning ? "Stop Bot" : "Start Bot") {
          model.state.isRunning ? model.stop() : model.start()
        }
        .disabled(model.working != nil || model.settings == nil)
        Button(model.entriesPaused ? "Allow New Entries" : "Pause New Entries") {
          model.setEntriesPaused(!model.entriesPaused)
        }
        .keyboardShortcut("p", modifiers: [.command, .shift])
        Button("Clear Halt…") { Task { await model.resume() } }
          .disabled(model.halt == nil)
        Divider()
        Button("Show Project Folder") { model.revealProject() }
      }
    }

    MenuBarExtra {
      MenuBarPanel(model: model)
    } label: {
      Image(systemName: model.menuIcon)
    }
    .menuBarExtraStyle(.window)
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    MainActor.assumeIsolated { AppModel.shared.appLaunched() }
  }

  /// Clicking the Dock icon with no window open brings the main window back.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { MainActor.assumeIsolated { AppModel.shared.openDashboard() } }
    return true
  }

  /// ⌘Q, the Dock's Quit and the app's own Quit button all ask about a running bot first.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    MainActor.assumeIsolated { AppModel.shared.shouldTerminate() }
  }

  /// Closing the window keeps the app (and the bot) going in the menu bar.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
