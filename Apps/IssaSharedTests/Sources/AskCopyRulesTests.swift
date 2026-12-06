import Foundation
import IssaAsk
import IssaUI
import Testing

@testable import IssaReader_iOS

/// The Ask AI design's rules, as tests (SPEC §2).
///
/// Every sentence the settings and the Ask sheet can show about where a
/// question goes says what Issa Reader sends and to whom, and then only
/// "Governed by {Company}'s privacy policy". None of them says what another
/// company does with it, and none promises that the book's title, author or
/// chapter names are left out. And every one of them can be read: 4.5:1 or
/// better against what it is drawn on, in both modes.
@Suite("Ask AI's words and colours")
@MainActor
struct AskCopyRulesTests {
    /// Every sentence that says where a question goes, or what it costs.
    static var disclosures: [String] {
        var all: [String] = [
            AskAICopy.bandDevice, AskAICopy.bandApple, AskAICopy.bandAccounts, AskAICopy.bandChatGPT,
            AskAICopy.labelQuestion, AskAICopy.labelBook, AskAICopy.applePolicyName,
            AskAICopy.spoilers, AskAICopy.rowNothingConnected, AskAICopy.masterOffNote,
            AskAICopy.defaultNote, AskAICopy.defaultNoteNone, AskAICopy.factFree, AskAICopy.factOffline,
            AskAICopy.deviceUnavailableBand, AskAICopy.deviceUnavailableFact,
            AskAICopy.appleFactCost, AskAICopy.appleFactFallback,
            AskAICopy.accountsFactCost, AskAICopy.accountsFactFallback, AskAICopy.accountsNote,
            AskAICopy.chipDevice, AskAICopy.chipApple, AskAICopy.pickerOffSubtitle,
            AskAICopy.appleConsentBody, AskAICopy.addIntro, AskAICopy.addChatGPTSubtitle,
            AskAICopy.addOpenAIKeySubtitle, AskAICopy.addAnthropicKeySubtitle, AskAICopy.anthropicWhy,
            AskAICopy.addFooter, AskAICopy.chatGPTIntro, AskAICopy.chatGPTFactCost, AskAICopy.factWhen,
            AskAICopy.chatGPTFactSignIn, AskAICopy.chatGPTFooter, AskAICopy.chatGPTSigningInFooter,
            AskAICopy.modelFooterPlan, AskAICopy.modelFooterKey,
            AskAICopy.manageFooterSignIn, AskAICopy.manageFooterKey, AskAICopy.signOutBody,
            AskAICopy.searchFactPassages, AskAICopy.searchFactLeaves, AskAICopy.searchFactTokens,
            AskAICopy.searchPage1, AskAICopy.searchPage2, AskAICopy.searchPage3, AskAICopy.searchPage4,
            AskAICopy.searchPageSource, AskAICopy.sheetCaptionChatGPT, AskAICopy.nudgeTitle, AskAICopy.nudgeBody,
            AskAICopy.skipParatextNote,
            AskAICopy.seriesDownloadAction,
            AskAICopy.seriesDownloadAllTitle,
            AskAICopy.seriesDownloadPartialTitle("Book 2"),
            AskAICopy.seriesDownloadNotDownloaded,
            AskAICopy.seriesDownloadingDetail,
            AskAICopy.seriesDownloadAll("Books 1–3"),
            AskAICopy.seriesDownloadPartial("Book 2", count: 1),
            AskAICopy.seriesDownloadPartial("Books 1–2", count: 2),
            AskAICopy.seriesDownloading("Books 1–3"),
            AskAICopy.seriesDownloadFailed("Book 2"),
            AskAICopy.voicePreparing, AskAICopy.voiceListening, AskAICopy.voiceDownloading,
            AskAICopy.voiceDidntCatchThat, AskAICopy.voiceMicDenied, AskAICopy.voiceUnsupported,
            AskAICopy.voiceDownloadFailed, AskAICopy.voiceAudioUnavailable, AskAICopy.voiceActionLabel,
            AskAICopy.voiceHoldHint, AskAICopy.voiceStopLabel, AskAICopy.voiceCancelLabel,
            AskAICopy.voiceOpenSettings, AskAICopy.voiceOnDeviceNote, AskAICopy.voiceDidYouMean("Alice"),
        ]
        for kind in ProviderKind.allCases {
            all += [
                AskAICopy.bandProvider(kind), AskAICopy.bandKey(kind), AskAICopy.policyName(kind),
                AskAICopy.chipProvider(kind), AskAICopy.keyFactCost(kind), AskAICopy.keyFooter(kind),
                AskAICopy.keyConsent(kind), AskAICopy.sheetCaptionKey(kind), AskAICopy.removeKeyBody(kind),
            ]
        }
        for answerer in AskAnswerer.allCases {
            for method in [AIKeys.AuthMethod.apiKey, .chatGPTOAuth] {
                all.append(AskDisclosure.caption(for: answerer, authMethod: method).heading)
            }
        }
        return all
    }

    /// What another company does with what it receives, and promises about
    /// what is left out of the book: never said.
    static let forbidden = [
        "store", "stored", "stores", "keep", "keeps", "kept", "retain", "retains", "train", "trains",
        "private", "privately", "secure", "securely", "title", "titles", "author", "authors",
        "chapter", "chapters",
    ]

    @Test("no disclosure speaks for another company or promises what is left out")
    func forbiddenWords() {
        for sentence in Self.disclosures {
            let words = Set(sentence.lowercased()
                .components(separatedBy: CharacterSet.letters.inverted)
                .filter { !$0.isEmpty })
            for word in Self.forbidden {
                #expect(!words.contains(word), "“\(sentence)” says “\(word)”")
            }
            // "Never sent" promises something is left out. The one sentence
            // that says it is about where Issa Reader itself sends a question
            // an account could not answer — nowhere — which the app does
            // promise, and which the design's copy says word for word.
            if sentence != AskAICopy.accountsFactFallback {
                #expect(!sentence.lowercased().contains("never sent"), "“\(sentence)”")
            }
        }
    }

    @Test("every place that sends something names both things it sends")
    func labelsWhereSomethingIsSent() {
        #expect(AskDisclosure.apple.showsLabels)
        #expect(AskDisclosure.accounts.showsLabels)
        #expect(AskDisclosure.chatGPT.showsLabels)
        for kind in ProviderKind.allCases {
            #expect(AskDisclosure.provider(kind).showsLabels)
            #expect(AskDisclosure.key(kind).showsLabels)
        }
        #expect(!AskDisclosure.device.showsLabels, "nothing leaves the device, so nothing is listed")
    }

    // MARK: - Contrast

    /// Ink and what it is drawn on, as the pages draw them.
    struct Pairing: Sendable, CustomTestStringConvertible {
        var name: String
        var ink: ColorPair
        var ground: ColorPair
        var testDescription: String { name }
    }

    nonisolated static let surface = ColorPair(light: 0xFFFDF8, dark: 0x1C1915)
    nonisolated static let paper = ColorPair(light: 0xEFE8DC, dark: 0x17150F)
    nonisolated static let raised = ColorPair(light: 0xF6F1E9, dark: 0x26302F)
    nonisolated static let inkSecondary = ColorPair(light: 0x5F584C, dark: 0xC9BEAC)
    nonisolated static let ink = ColorPair(light: 0x221F1A, dark: 0xF4EFE3)
    nonisolated static let white = ColorPair(light: 0xFFFFFF, dark: 0xFFFFFF)

    nonisolated static let pairings: [Pairing] = {
        var all = [
            Pairing(name: "secondary ink on a card", ink: inkSecondary, ground: surface),
            Pairing(name: "secondary ink on the paper", ink: inkSecondary, ground: paper),
            Pairing(name: "secondary ink on an account row", ink: inkSecondary, ground: raised),
            Pairing(name: "a link on a card", ink: Palette.tangerineText, ground: surface),
            Pairing(name: "a link on the paper", ink: Palette.tangerineText, ground: paper),
            Pairing(name: "a primary button's label", ink: white, ground: Palette.tangerineButton),
            Pairing(name: "a label chip in a band", ink: ink, ground: surface),
        ]
        for (name, tone) in [
            ("device", Palette.Band.device), ("apple", Palette.Band.apple),
            ("provider", Palette.Band.provider), ("warning", Palette.Band.warning),
            ("neutral", Palette.Band.neutral),
        ] {
            all.append(Pairing(name: "the \(name) band's heading", ink: tone.ink, ground: tone.fill))
            all.append(Pairing(name: "the \(name) icon on its circle", ink: tone.ink, ground: tone.badge))
        }
        // The Add pill's label and the failed series download card pairings.
        all.append(Pairing(name: "the Add pill", ink: Palette.tangerineText, ground: Palette.Band.provider.badge))
        all.append(Pairing(name: "warning card detail", ink: inkSecondary, ground: Palette.Band.warning.fill))
        all.append(Pairing(name: "warning card dismiss", ink: Palette.Band.warning.ink, ground: Palette.Band.warning.fill))
        return all
    }()

    @Test("disclosure text is 4.5:1 or better, light and dark", arguments: pairings)
    func contrast(_ pairing: Pairing) {
        let light = ColorPair.contrast(pairing.ink.light, pairing.ground.light)
        let dark = ColorPair.contrast(pairing.ink.dark, pairing.ground.dark)
        #expect(light >= 4.5, "light \(light)")
        #expect(dark >= 4.5, "dark \(dark)")
    }

    @Test("the contrast arithmetic agrees with WCAG's own examples")
    func contrastArithmetic() {
        #expect(abs(ColorPair.contrast(0x000000, 0xFFFFFF) - 21) < 0.01)
        #expect(abs(ColorPair.contrast(0x777777, 0xFFFFFF) - 4.48) < 0.02)
    }
}
