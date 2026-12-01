import AppKit
import SwiftUI

/// Draws the overview and the menu bar panel into PNG files (for checking the layout). Native controls such as
/// buttons and tables are drawn as placeholders by SwiftUI's renderer; the real app shows them normally.
@MainActor
func saveSnapshots(model: AppModel, to dir: URL) {
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  for scheme in [ColorScheme.light, .dark] {
    let suffix = scheme == .dark ? "-dark" : "-light"
    save(MenuBarPanel(model: model), width: 300, scheme: scheme, to: dir.appendingPathComponent("menu\(suffix).png"))
    save(OverviewContent(model: model), width: 1180, scheme: scheme, to: dir.appendingPathComponent("overview\(suffix).png"))
  }
}

@MainActor
private func save<V: View>(_ view: V, width: CGFloat, scheme: ColorScheme, to url: URL) {
  let renderer = ImageRenderer(
    content: view.frame(width: width).background(Theme.background).environment(\.colorScheme, scheme))
  renderer.scale = 2
  guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
    let png = rep.representation(using: .png, properties: [:])
  else { return }
  try? png.write(to: url)
}
