import Foundation
import IssaAsk
import IssaCore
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
            AskAICopy.labelQuestion, AskAICopy.labelBook, AskAICopy.labelEarlierBooks,
            AskAICopy.applePolicyName,
            AskAICopy.spoilers, AskAICopy.rowNothingConnected, AskAICopy.masterOffNote,
            AskAICopy.defaultNote, AskAICopy.defaultNoteNone, AskAICopy.factFree, AskAICopy.factOffline,
            AskAICopy.deviceUnavailableBand, AskAICopy.deviceUnavailableFact,
            AskAICopy.appleFactCost, AskAICopy.appleFactFallback,
            AskAICopy.accountsFactCost, AskAICopy.accountsFactFallback, AskAICopy.accountsNote,
            AskAICopy.chipDevice, AskAICopy.chipApple, AskAICopy.pickerOffSubtitle,
            AskAICopy.appleConsentBody, AskAICopy.appleConsentSent, AskAICopy.addIntro,
            AskAICopy.addChatGPTSubtitle,
            AskAICopy.addOpenAIKeySubtitle, AskAICopy.addAnthropicKeySubtitle, AskAICopy.anthropicWhy,
            AskAICopy.addFooter, AskAICopy.chatGPTIntro, AskAICopy.chatGPTFactCost, AskAICopy.factWhen,
            AskAICopy.chatGPTFactSignIn, AskAICopy.chatGPTConsent, AskAICopy.chatGPTFooter,
            AskAICopy.chatGPTSigningInFooter,
            AskAICopy.modelFooterPlan, AskAICopy.modelFooterKey,
            AskAICopy.manageFooterSignIn, AskAICopy.manageFooterKey, AskAICopy.signOutBody,
            AskAICopy.searchFactPassages, AskAICopy.searchFactLeaves, AskAICopy.searchFactTokens,
            AskAICopy.searchPage1, AskAICopy.searchPage2, AskAICopy.searchPage3, AskAICopy.searchPage4,
            AskAICopy.searchPageSource, AskAICopy.sheetCaptionChatGPT, AskAICopy.nudgeTitle, AskAICopy.nudgeBody,
            AskAICopy.searchReadyWhy, AskAICopy.searchRemoveBody("307 MB"), AskAICopy.searchAutoNote("307 MB"),
            AskAICopy.searchAskTitle, AskAICopy.searchAskBody("307 MB"), AskAICopy.searchWaiting,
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
            AskAICopy.addCustomServerSubtitle, AskAICopy.bandServer("localhost:11434"),
            AskAICopy.serverGovernedBy, AskAICopy.serverFooter, AskAICopy.serverInvalidURL,
            AskAICopy.serverHTTPWarning, AskAICopy.serverFactCost, AskAICopy.serverConsent("localhost:11434"),
            AskAICopy.modelFooterServer, AskAICopy.manageFooterServer,
            AskAICopy.removeServerBody, AskAICopy.sheetCaptionServer("localhost:11434"),
            AskAICopy.chipServer("localhost:11434"),
            AskAICopy.seriesSwitchTitle, AskAICopy.seriesSwitchNote, AskAICopy.seriesHiddenHeader,
            AskAICopy.seriesHiddenNote, AskAICopy.seriesHiddenWaiting, AskAICopy.seriesHiddenWaitingForWiFi,
            AskAICopy.seriesHiddenDownloading(42),
        ]
        // The line that says what each place is sent, in the picker and in
        // the cards' bands, and the bands as VoiceOver reads them with it.
        all += AskAnswerer.allCases.map(AskAICopy.sent(for:))
        all += [
            AskDisclosure.apple.spoken(sentence: AskAISettingsPage.appleBandSentence),
            AskDisclosure.accounts.spoken(sentence: AskAISettingsPage.accountsBandSentence),
        ]
        // The caption under the Ask sheet's send buttons, in each of its
        // shapes: one earlier book or several, with a book that is not
        // downloaded, and with one that could not be opened.
        all += Self.seriesCaptions
        for kind in ProviderKind.allCases {
            all += [
                AskAICopy.bandProvider(kind), AskAICopy.bandKey(kind), AskAICopy.policyName(kind),
                AskAICopy.chipProvider(kind), AskAICopy.keyFactCost(kind), AskAICopy.keyFooter(kind),
                AskAICopy.keyConsent(kind), AskAICopy.sheetCaptionKey(kind), AskAICopy.removeKeyBody(kind),
            ]
        }
        for answerer in AskAnswerer.allCases {
            for method in [AIKeys.AuthMethod.apiKey, .chatGPTOAuth, .noKey] {
                for offersSeries in [false, true] {
                    // As VoiceOver reads the band: the heading and every
                    // label under it.
                    all.append(AskDisclosure.caption(
                        for: answerer, authMethod: method, offersSeries: offersSeries, serverHost: "localhost:11434",
                    ).spoken)
                }
            }
        }
        return all
    }

    /// `AskSeriesResolution.scopeCaption`, as the sheet can show it. Its
    /// words come from the books' numbers alone, so the books are stubs.
    static var seriesCaptions: [String] {
        func entry(_ number: Int) -> SeriesGroup.EarlierBooks.Entry {
            let json: [String: Any] = [
                "uuid": "book-\(number)", "title": "Book",
                "authors": [], "narrators": [], "creators": [], "collections": [], "identifiers": [],
                "tags": [], "series": [],
            ]
            let book = try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
            return SeriesGroup.EarlierBooks.Entry(
                book: book, number: number, fileURL: URL(fileURLWithPath: "/dev/null"),
            )
        }
        let one = AskSeriesResolution(currentNumber: 2, usable: [entry(1)], missingNumbers: [])
        let gaps = AskSeriesResolution(
            currentNumber: 5, usable: [entry(1), entry(2)], missingNumbers: [3], failedNumbers: [4],
        )
        return [
            one.scopeCaption(omittingMissing: false),
            gaps.scopeCaption(omittingMissing: false),
            gaps.scopeCaption(omittingMissing: true),
        ]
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
            // "Never sent" promises something is left out. One sentence says
            // it, and it promises what Issa Reader itself does: where it sends
            // a question an account could not answer — nowhere — in the
            // design's own words. That is not the promise the rule is about,
            // that a book's name is left out of its own text.
            if !Self.promisesOfItsOwn.contains(sentence) {
                #expect(!sentence.lowercased().contains("never sent"), "“\(sentence)”")
            }
        }
    }

    static var promisesOfItsOwn: [String] { [AskAICopy.accountsFactFallback] }

    // MARK: - What each band lists

    /// Every band a place that sends something is drawn with, outside the Ask
    /// sheet: the cards, the consent pages, the key pages and the manage pages.
    static var bandsThatSend: [AskDisclosure] {
        var bands: [AskDisclosure] = [.apple, .accounts, .chatGPT]
        for kind in ProviderKind.allCases { bands += [.provider(kind), .key(kind)] }
        return bands
    }

    @Test("every place that sends something names all three things it can be sent")
    func labelsWhereSomethingIsSent() {
        for band in Self.bandsThatSend {
            #expect(band.sent == [.question, .book, .earlierBooks], "\(band.heading)")
            #expect(band.sent.map(\.title) == [
                "Your question", "The book so far", "Earlier books, if you ask across the series",
            ], "\(band.heading)")
            #expect(band.showsLabels)
        }
        #expect(AskDisclosure.device.sent.isEmpty, "nothing leaves the device, so nothing is listed")
        #expect(!AskDisclosure.device.showsLabels)
        #expect(AskDisclosure.warning("This iPhone can’t run Apple Intelligence.").sent.isEmpty)
    }

    @Test("VoiceOver hears the heading and every label as one sentence")
    func bandsAreSpokenWhole() {
        #expect(AskDisclosure.apple.spoken
            == "Sent to Apple when you ask with it: Your question, The book so far, Earlier books, if you ask across the series")
        for band in Self.bandsThatSend {
            for label in band.sent { #expect(band.spoken.contains(label.title), "\(band.heading)") }
        }
        #expect(AskDisclosure.device.spoken == AskAICopy.bandDevice, "nothing is listed after it")
    }

    /// The sheet speaks for one book. Where that book has earlier ones on the
    /// device to send, its band names them; where it has none, it does not
    /// name what this question cannot send.
    @Test("the Ask sheet's band names earlier books only where it offers to send them")
    func sheetBandFollowsTheSeriesOffer() {
        for answerer in [AskAnswerer.cloud, .openAI, .anthropic] {
            for method in [AIKeys.AuthMethod.apiKey, .chatGPTOAuth] {
                let offered = AskDisclosure.caption(for: answerer, authMethod: method, offersSeries: true)
                #expect(offered.sent == [.question, .book, .earlierBooks], "\(answerer)")
                let single = AskDisclosure.caption(for: answerer, authMethod: method, offersSeries: false)
                #expect(single.sent == [.question, .book], "\(answerer)")
            }
        }
        for offersSeries in [false, true] {
            let device = AskDisclosure.caption(for: .device, authMethod: .apiKey, offersSeries: offersSeries)
            #expect(device.sent.isEmpty, "the device is sent nothing, series or not")
        }
    }

    // MARK: - What a reader agrees to

    /// The two halves every consent has: what a question sends and to whom,
    /// and what a question across a series adds. A review of 1.11.0 found the
    /// second half said nowhere but under the Ask sheet's send buttons.
    @Test("every consent says what a question sends, and what a series question adds")
    func consentsNameTheSeries() {
        var consents = [
            (AskAICopy.appleConsentSent, "Apple"),
            (AskAICopy.chatGPTConsent, "OpenAI"),
            (AskAICopy.serverConsent("localhost:11434"), "localhost:11434"),
        ]
        for kind in ProviderKind.allCases { consents.append((AskAICopy.keyConsent(kind), kind.displayName)) }
        for (sentence, company) in consents {
            #expect(sentence.contains("your question"), "“\(sentence)”")
            #expect(sentence.contains("up to your place"), "“\(sentence)”")
            #expect(sentence.lowercased().contains("are sent to \(company.lowercased())."), "“\(sentence)”")
            #expect(sentence.contains("If you ask across a series, passages from the earlier books"), "“\(sentence)”")
        }
        // A reader's own account is sent the book so far, not a selection of
        // it; Apple's servers are sent passages. The sentences do not blur
        // the two.
        #expect(AskAICopy.appleConsentSent.contains("passages from the book up to your place"))
        #expect(AskAICopy.chatGPTConsent.contains("your question and the book up to your place"))
        #expect(AskAICopy.keyConsent(.anthropic).contains("your question and the book up to your place"))
    }

    // MARK: - What each place is sent

    /// Engineer's words the line that says what is sent must not use
    /// (the house rule, 17 Dec 2026): it says the most that could be sent,
    /// in plain words.
    static let engineerTerms = ["passage", "passages", "token", "tokens", "identifier", "identifiers", "code", "codes"]

    @Test("each place's line says what it is sent")
    func eachPlaceSaysWhatItIsSent() {
        // The device makes the answer itself, and says so, naming itself.
        #expect(AskAICopy.sent(for: .device) == "The answer is made on this \(AskDevice.noun).")
        // Every place off the device is sent the same, and says the most it
        // could be: every question, and the book up to the reader's place.
        for place in AskAnswerer.allCases where place != .device {
            #expect(AskAICopy.sent(for: place) == "Your questions and the book up to this point.", "\(place)")
        }
        for place in AskAnswerer.allCases {
            let words = Set(AskAICopy.sent(for: place).lowercased()
                .components(separatedBy: CharacterSet.letters.inverted)
                .filter { !$0.isEmpty })
            for term in Self.engineerTerms {
                #expect(!words.contains(term), "\(place) says “\(term)”")
            }
        }
    }

    /// The Default picker's rows and the two cards that send say what is
    /// sent with the same function, so a change to one is a change to all.
    @Test("the cards and the picker say it in the same words")
    func cardsAndPickerAgree() {
        #expect(AskAISettingsPage.appleBandSentence == AskDefaultPicker.sentLine(for: .cloud))
        for kind in ProviderKind.allCases {
            #expect(AskAISettingsPage.accountsBandSentence == AskDefaultPicker.sentLine(for: AskAnswerer(kind)), "\(kind)")
        }
        for place in AskAnswerer.allCases {
            #expect(AskDefaultPicker.sentLine(for: place) == AskAICopy.sent(for: place), "\(place)")
        }
        // VoiceOver hears the band's heading and then the line, as one.
        #expect(AskDisclosure.apple.spoken(sentence: AskAISettingsPage.appleBandSentence)
            == "Sent to Apple when you ask with it: Your questions and the book up to this point.")
        #expect(AskDisclosure.accounts.spoken(sentence: AskAISettingsPage.accountsBandSentence)
            == "Sent to the account you ask with: Your questions and the book up to this point.")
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
            Pairing(name: "the line in Apple's band", ink: ink, ground: Palette.Band.apple.fill),
            Pairing(name: "the line in the accounts' band", ink: ink, ground: Palette.Band.provider.fill),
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
