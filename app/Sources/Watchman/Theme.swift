import AppKit
import SwiftUI
import WatchmanCore

/// The app's design system: neutral graphite (or paper white in light mode), one restrained steel-blue accent,
/// and muted green and red kept for results only. Flat surfaces with hairline borders, no glows or gradients.
/// Spacing on a 4/8-point grid, four type sizes, two weights, tabular figures for every number.
enum Theme {
  // Colours (light, dark)
  static let background = dynamic(0xF5F6F8, 0x101114)
  static let sidebar = dynamic(0xECEEF1, 0x0B0C0E)
  static let surface = dynamic(0xFFFFFF, 0x17181B)
  static let surfaceAlt = dynamic(0xF1F3F5, 0x1E1F23)
  static let border = dynamic(0xE1E4E8, 0x27292E)
  static let text = dynamic(0x16181C, 0xE8E9EB)
  static let textSecondary = dynamic(0x5A606A, 0x9DA1A9)
  static let textTertiary = dynamic(0x8B919B, 0x686C74)
  static let accent = dynamic(0x2F5FD0, 0x6B93F0)
  static let gain = dynamic(0x16895C, 0x3BA776)
  static let loss = dynamic(0xC93A3F, 0xE0565B)
  static let warning = dynamic(0xA86E12, 0xD6A045)
  static let onAccent = Color.white

  // Type: four sizes, two weights
  static let hero = Font.system(size: 26, weight: .semibold).monospacedDigit()
  static let title = Font.system(size: 15, weight: .semibold)
  static let titleNumber = Font.system(size: 15, weight: .semibold).monospacedDigit()
  static let body = Font.system(size: 13)
  static let bodyNumber = Font.system(size: 13).monospacedDigit()
  static let bodyStrong = Font.system(size: 13, weight: .semibold)
  static let caption = Font.system(size: 11)
  static let captionNumber = Font.system(size: 11).monospacedDigit()
  static let captionStrong = Font.system(size: 11, weight: .semibold)
  static let mono = Font.system(size: 11, design: .monospaced)

  // Spacing (4/8-point grid) and shape
  static let s4: CGFloat = 4
  static let s8: CGFloat = 8
  static let s12: CGFloat = 12
  static let s16: CGFloat = 16
  static let s24: CGFloat = 24
  static let s32: CGFloat = 32
  static let radius: CGFloat = 10

  /// Green for gains, red for losses, grey for nothing.
  static func result(_ x: Double) -> Color { x > 0.00049 ? gain : x < -0.00049 ? loss : textSecondary }

  /// The app's own icon (read from the bundle, so it works before the app has finished launching).
  static var appIcon: Image { Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage()) }

  private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    })
  }
}

/// A panel: flat surface, a hairline border, nothing else.
struct Card<Content: View>: View {
  var title: String? = nil
  var trailing: AnyView? = nil
  var padding: CGFloat = Theme.s16
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s12) {
      if title != nil || trailing != nil {
        HStack(alignment: .firstTextBaseline) {
          if let title { Text(title).font(Theme.bodyStrong).foregroundStyle(Theme.text) }
          Spacer(minLength: Theme.s8)
          trailing
        }
      }
      content()
    }
    .padding(padding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
  }
}

/// A small neutral tag, e.g. "2 open" or "read-only".
struct Chip: View {
  let text: String
  var color: Color = Theme.textSecondary
  var icon: String? = nil

  var body: some View {
    HStack(spacing: Theme.s4) {
      if let icon { Image(systemName: icon).font(.system(size: 9, weight: .semibold)) }
      Text(text).font(Theme.captionStrong).monospacedDigit()
    }
    .foregroundStyle(color)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
  }
}

/// A result as plain coloured figures: "+85.4%" or "-34.1%".
struct ResultText: View {
  let pct: Double
  var font: Font = Theme.bodyNumber
  var body: some View { Text(Fmt.pct(pct)).font(font).foregroundStyle(Theme.result(pct)) }
}

/// Kept for places that want a tinted result tag.
struct ResultChip: View {
  let pct: Double
  var body: some View {
    Text(Fmt.pct(pct)).font(Theme.captionStrong).monospacedDigit()
      .foregroundStyle(Theme.result(pct))
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(Theme.result(pct).opacity(0.10), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
  }
}

/// The primary button: solid accent, white label.
struct PrimaryButtonStyle: ButtonStyle {
  var color: Color = Theme.accent
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Theme.bodyStrong)
      .foregroundStyle(Theme.onAccent)
      .padding(.horizontal, Theme.s12)
      .frame(minHeight: 28)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(color.opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)))
      .contentShape(Rectangle())
  }
}

/// The secondary button: the surface colour with a hairline border.
struct SecondaryButtonStyle: ButtonStyle {
  var color: Color = Theme.text
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Theme.bodyStrong)
      .foregroundStyle(color.opacity(enabled ? 1 : 0.4))
      .padding(.horizontal, Theme.s12)
      .frame(minHeight: 28)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(configuration.isPressed ? Theme.surfaceAlt : Theme.surface)
          .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)))
      .contentShape(Rectangle())
  }
}

/// A square icon button for toolbars (refresh and the like).
struct IconButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(Theme.textSecondary)
      .frame(width: 28, height: 28)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(configuration.isPressed ? Theme.surfaceAlt : Theme.surface)
          .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)))
      .contentShape(Rectangle())
  }
}

/// A plain empty state: an icon, a line of guidance and, optionally, an action.
struct EmptyState<Action: View>: View {
  let icon: String
  let title: String
  let message: String
  @ViewBuilder var action: () -> Action

  var body: some View {
    VStack(spacing: Theme.s8) {
      Image(systemName: icon).font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.textTertiary)
      Text(title).font(Theme.bodyStrong).foregroundStyle(Theme.text)
      Text(message).font(Theme.caption).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
        .frame(maxWidth: 360)
      action().padding(.top, Theme.s4)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Theme.s16)
  }
}

extension EmptyState where Action == EmptyView {
  init(icon: String, title: String, message: String) {
    self.init(icon: icon, title: title, message: message) { EmptyView() }
  }
}

/// A label above a value: the value carries the weight.
struct Stat: View {
  let label: String
  let value: String
  var color: Color = Theme.text
  var detail: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s4) {
      Text(label).font(Theme.caption).foregroundStyle(Theme.textTertiary)
      Text(value).font(Theme.titleNumber).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
      if let detail { Text(detail).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A thin divider in the border colour.
struct Hairline: View {
  var body: some View { Rectangle().fill(Theme.border).frame(height: 1) }
}
