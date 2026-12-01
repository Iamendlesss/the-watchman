import Foundation

/// Number formatting shared by the menu and the dashboard.
public enum Fmt {
  /// 0.123 → "+12.3%". `signed: false` drops the plus sign.
  public static func pct(_ x: Double, digits: Int = 1, signed: Bool = true) -> String {
    let scale = pow(10, Double(digits))
    let v = (x * 100 * scale).rounded() / scale // rounded first, so -0.04% shows as 0.0%, never -0.0%
    let body = String(format: "%.\(digits)f%%", abs(v))
    if v < 0 { return "-" + body }
    return signed && v > 0 ? "+" + body : body
  }

  public static func sol(_ x: Double, digits: Int = 4) -> String {
    String(format: "%.\(digits)f SOL", x)
  }

  public static func signedSol(_ x: Double, digits: Int = 4) -> String {
    (x > 0 ? "+" : "") + String(format: "%.\(digits)f", x)
  }

  /// 8040 → "2h 14m", 2700 → "45m", 38 → "38s", 200000 → "2d 7h".
  public static func duration(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded()))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h \((s % 3600) / 60)m" }
    return "\(s / 86400)d \((s % 86400) / 3600)h"
  }

  public static func count(_ n: Int) -> String {
    n.formatted(.number.grouping(.automatic))
  }

  public static func multiple(_ x: Double) -> String { String(format: "%.2fx", x) }

  /// Up to four decimals without trailing zeros: 5 → "5", 3.75 → "3.75".
  public static func trim(_ x: Double) -> String {
    var s = String(format: "%.4f", x)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s.removeLast() }
    return s
  }
}
