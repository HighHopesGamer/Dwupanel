import Foundation
import Observation

enum AppLanguage: String, CaseIterable, Sendable {
    case automatic, pl, en, de

    /// Automatic follows the system language when supported, otherwise Polish.
    static func resolve(_ choice: AppLanguage, preferred: [String]) -> String {
        guard choice == .automatic else { return choice.rawValue }
        let code = preferred.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        return code.flatMap(AppLanguage.init(rawValue:))?.rawValue ?? AppLanguage.pl.rawValue
    }

    /// The system-wide list; the app's own domain is overridden in `Localizer`.
    static var systemPreferred: [String] {
        CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication,
                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
    }
}

/// Looks texts up in the chosen language, so that changing it needs no restart.
@MainActor @Observable
final class Localizer {
    static let shared = Localizer()

    private(set) var code = "pl"
    private(set) var locale = Locale(identifier: "pl")
    private var bundle = Bundle.main
    private static let base = Bundle(for: Localizer.self)

    var choice: AppLanguage = .automatic {
        didSet {
            UserDefaults.standard.set(choice.rawValue, forKey: "language")
            apply()
        }
    }

    init(choice: AppLanguage? = nil) {
        self.choice = choice ?? UserDefaults.standard.string(forKey: "language").flatMap(AppLanguage.init) ?? .automatic
        apply()
    }

    private func apply() {
        code = AppLanguage.resolve(choice, preferred: AppLanguage.systemPreferred)
        locale = Locale(identifier: code)
        bundle = Self.base.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? Self.base
        // Standard macOS menus (Edit, Window) follow this from the next launch.
        UserDefaults.standard.set([code], forKey: "AppleLanguages")
    }

    func callAsFunction(_ key: String, _ arguments: CVarArg...) -> String {
        let format = bundle.localizedString(forKey: key, value: nil, table: nil)
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }

    func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file).locale(locale))
    }

    func date(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: locale))
    }

    func text(_ reason: Issue.Reason) -> String {
        switch reason {
        case .system(let code):
            switch code {
            case EACCES, EPERM: self("issue.permission")
            case ENOSPC, EDQUOT: self("issue.noSpace")
            case ENOENT: self("issue.notFound")
            case EEXIST: self("issue.exists")
            case EROFS: self("issue.readOnly")
            case EFBIG: self("issue.tooBig")
            case ENAMETOOLONG, EILSEQ, EINVAL: self("issue.badName")
            default: self("issue.system", Int(code), String(cString: strerror(code)))
            }
        case .sourceChanged: self("issue.sourceChanged")
        case .targetChanged: self("issue.targetChanged")
        case .targetAppeared: self("issue.targetAppeared")
        case .verificationFailed: self("issue.verification")
        case .trashFailed: self("issue.trash")
        case .bundleNeedsTrash: self("issue.bundle")
        case .specialFile: self("issue.special")
        case .oldVersionKeptAside: self("issue.keptAside")
        case .sourceKept: self("issue.sourceKept")
        case .unsafeName: self("issue.unsafeName")
        case .damaged: self("issue.damaged")
        case .checksumMismatch: self("issue.checksum")
        }
    }
}
