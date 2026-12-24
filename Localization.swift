import Foundation

enum AppLanguage: String, CaseIterable {
  case english = "en"
  case chinese = "zh-Hans"

  var displayName: String { self == .english ? text("English") : text("Simplified Chinese") }
  var locale: Locale { Locale(identifier: rawValue) }

  // Use a specific bundle so switching languages never changes the system locale
  // or requires a restart. The source literals are the English fallback.
  private static let chineseBundle = Bundle.main.resourceURL
    .flatMap { Bundle(url: $0.appendingPathComponent("zh-Hans.lproj")) }

  func text(_ key: String) -> String {
    guard self == .chinese else { return key }
    return Self.chineseBundle?.localizedString(forKey: key, value: key, table: nil) ?? key
  }
}

final class LanguageCenter {
  private static let key = "owlid.language"
  static let changed = Notification.Name("OwlidLanguageChanged")
  #if CHECKS || PREVIEW
  static let shared = LanguageCenter(defaults: UserDefaults(suiteName: "local.Owlid.language.\(UUID())")!)
  #else
  static let shared = LanguageCenter(defaults: .standard)
  #endif
  private let defaults: UserDefaults
  private(set) var language: AppLanguage

  init(defaults: UserDefaults) {
    self.defaults = defaults
    language = AppLanguage(rawValue: defaults.string(forKey: Self.key) ?? "") ?? .english
  }

  func set(_ next: AppLanguage) {
    guard next != language else { return }
    defaults.set(next.rawValue, forKey: Self.key)
    language = next
    NotificationCenter.default.post(name: Self.changed, object: next)
  }
}

func L(_ key: String) -> String { LanguageCenter.shared.language.text(key) }
