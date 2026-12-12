import Foundation
import Testing

@MainActor @Suite struct LocalizerTests {
    @Test func languageResolution() {
        #expect(AppLanguage.resolve(.automatic, preferred: ["de-AT", "en"]) == "de")
        #expect(AppLanguage.resolve(.automatic, preferred: ["en-GB"]) == "en")
        #expect(AppLanguage.resolve(.automatic, preferred: ["fr-FR", "en"]) == "pl")
        #expect(AppLanguage.resolve(.automatic, preferred: []) == "pl")
        #expect(AppLanguage.resolve(.en, preferred: ["pl-PL"]) == "en")
    }

    @Test(arguments: [
        (AppLanguage.pl, 1, "1 element"), (.pl, 3, "3 elementy"), (.pl, 5, "5 elementów"), (.pl, 12, "12 elementów"),
        (.pl, 22, "22 elementy"), (.pl, 0, "0 elementów"),
        (.en, 1, "1 item"), (.en, 2, "2 items"), (.de, 1, "1 Objekt"), (.de, 2, "2 Objekte"),
    ])
    func plurals(language: AppLanguage, count: Int, expected: String) {
        #expect(Localizer(choice: language)("status.items", count) == expected)
    }

    @Test(arguments: [AppLanguage.pl, .en, .de])
    func everyIssueAndPolicyHasText(language: AppLanguage) {
        let loc = Localizer(choice: language)
        for policy in ConflictPolicy.allCases {
            #expect(!loc("policy.\(policy.rawValue)").hasPrefix("policy."))
            #expect(!loc("policy.\(policy.rawValue).info").hasPrefix("policy."))
        }
        let reasons: [Issue.Reason] = [.system(EACCES), .system(ENOSPC), .system(EIO), .sourceChanged, .targetChanged, .targetAppeared,
                                       .verificationFailed, .trashFailed, .bundleNeedsTrash, .specialFile, .oldVersionKeptAside, .sourceKept]
        for reason in reasons { #expect(!loc.text(reason).hasPrefix("issue.")) }
        #expect(loc("run.bytes", "1", "2").contains("1"))
    }
}
