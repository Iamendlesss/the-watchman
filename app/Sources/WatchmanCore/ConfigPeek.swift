import Foundation

/// Reads one value from the user's config/config.json, for display only. The app never writes the config.
public enum ConfigPeek {
  /// `wallet.startingSol`, or nil when the file or the field is missing (the bot then uses its default).
  public static func startingSol(projectDir: URL) -> Double? {
    let url = projectDir.appendingPathComponent("config/config.json")
    guard let data = try? Data(contentsOf: url),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let wallet = json["wallet"] as? [String: Any]
    else { return nil }
    return (wallet["startingSol"] as? NSNumber)?.doubleValue
  }
}
