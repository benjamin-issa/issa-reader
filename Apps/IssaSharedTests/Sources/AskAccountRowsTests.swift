import Foundation
import IssaAsk
import Testing

@testable import IssaReader_iOS

/// The accounts card on Settings › Ask AI: the three ways to connect, each
/// its own row, and each row's Add opening its own page — never the choice
/// of all three again (a tester's report on 1.9.0 (73): OpenAI's Add listed
/// Anthropic's key, while Anthropic's went straight to its key page).
@Suite("The accounts card's rows")
@MainActor
struct AskAccountRowsTests {
    private typealias Slot = AskAccountSlot

    private func slots(
        connected: [ProviderKind: AIKeys.AuthMethod] = [:],
        lost: [ProviderKind: AIKeys.AuthMethod] = [:],
    ) -> [Slot] {
        AskAISettingsPage.accountSlots(connected: connected, lost: lost)
    }

    @Test("With nothing connected, the four ways are offered in order, each with what it costs")
    func nothingConnected() {
        #expect(slots() == [
            .add(.chatGPT, subtitle: AskAICopy.addChatGPTSubtitle),
            .add(.openAIKey, subtitle: AskAICopy.addOpenAIKeySubtitle),
            .add(.anthropicKey, subtitle: AskAICopy.addAnthropicKeySubtitle),
            .add(.openAICompatible, subtitle: AskAICopy.addCustomServerSubtitle),
        ])
    }

    @Test("Each row's Add opens its own way in, by identity")
    func eachAddOpensItsOwnPage() {
        let starts = slots().map(\.method.start)
        #expect(starts == [.chatGPT, .key(.openAI), .key(.anthropic), .customServer])
        #expect(!starts.contains(.options))
        #expect(Set(starts).count == 4)
    }

    @Test("ChatGPT connected: its row is the account, and the OpenAI key says it replaces the sign-in")
    func chatGPTConnected() {
        #expect(slots(connected: [.openAI: .chatGPTOAuth]) == [
            .connected(.chatGPT),
            .add(.openAIKey, subtitle: AskAICopy.addReplacesChatGPT),
            .add(.anthropicKey, subtitle: AskAICopy.addAnthropicKeySubtitle),
            .add(.openAICompatible, subtitle: AskAICopy.addCustomServerSubtitle),
        ])
    }

    @Test("An OpenAI key connected: its row is the account, and ChatGPT says it replaces the key")
    func openAIKeyConnected() {
        #expect(slots(connected: [.openAI: .apiKey]) == [
            .add(.chatGPT, subtitle: AskAICopy.addReplacesKey),
            .connected(.openAIKey),
            .add(.anthropicKey, subtitle: AskAICopy.addAnthropicKeySubtitle),
            .add(.openAICompatible, subtitle: AskAICopy.addCustomServerSubtitle),
        ])
    }

    @Test("Anthropic connected alone leaves both OpenAI ways as they were")
    func anthropicConnected() {
        #expect(slots(connected: [.anthropic: .apiKey]) == [
            .add(.chatGPT, subtitle: AskAICopy.addChatGPTSubtitle),
            .add(.openAIKey, subtitle: AskAICopy.addOpenAIKeySubtitle),
            .connected(.anthropicKey),
            .add(.openAICompatible, subtitle: AskAICopy.addCustomServerSubtitle),
        ])
    }

    @Test("OpenAI-compatible server shows as connected both with and without an API key")
    func customServerConnectedBothAuthModes() {
        #expect(slots(connected: [.openAICompatible: .noKey]).last == .connected(.openAICompatible))
        #expect(slots(connected: [.openAICompatible: .apiKey]).last == .connected(.openAICompatible))
    }

    @Test("Both providers connected")
    func bothConnected() {
        #expect(slots(connected: [.openAI: .chatGPTOAuth, .anthropic: .apiKey]) == [
            .connected(.chatGPT),
            .add(.openAIKey, subtitle: AskAICopy.addReplacesChatGPT),
            .connected(.anthropicKey),
            .add(.openAICompatible, subtitle: AskAICopy.addCustomServerSubtitle),
        ])
    }

    @Test("A sign-in that no longer reads is its own row, and the key still says it replaces it")
    func lostSignIn() {
        let rows = slots(lost: [.openAI: .chatGPTOAuth])
        #expect(rows == [
            .lost(.chatGPT),
            .add(.openAIKey, subtitle: AskAICopy.addReplacesChatGPT),
            .add(.anthropicKey, subtitle: AskAICopy.addAnthropicKeySubtitle),
            .add(.openAICompatible, subtitle: AskAICopy.addCustomServerSubtitle),
        ])
        // Entering it again opens ChatGPT's page.
        #expect(rows[0].method.start == .chatGPT)
    }

    @Test("Keys that no longer read are their own rows, and open their own key pages")
    func lostKeys() {
        let rows = slots(lost: [.openAI: .apiKey, .anthropic: .apiKey])
        #expect(rows == [
            .add(.chatGPT, subtitle: AskAICopy.addReplacesKey),
            .lost(.openAIKey),
            .lost(.anthropicKey),
            .add(.openAICompatible, subtitle: AskAICopy.addCustomServerSubtitle),
        ])
        #expect(rows[1].method.start == .key(.openAI))
        #expect(rows[2].method.start == .key(.anthropic))
    }

    @Test("The add sheet's ways say what they replace as the card does, a lost key or sign-in included")
    func sheetSubtitles() {
        // Reached from None yet, where nothing reads: a stored key that no
        // longer reads is still what ChatGPT would replace.
        let lostKey = slots(lost: [.openAI: .apiKey])
        #expect(lostKey.addSubtitle(for: .chatGPT) == AskAICopy.addReplacesKey)
        #expect(lostKey.addSubtitle(for: .openAIKey) == AskAICopy.addOpenAIKeySubtitle)
        #expect(lostKey.addSubtitle(for: .anthropicKey) == AskAICopy.addAnthropicKeySubtitle)
        #expect(lostKey.addSubtitle(for: .openAICompatible) == AskAICopy.addCustomServerSubtitle)

        let lostSignIn = slots(lost: [.openAI: .chatGPTOAuth])
        #expect(lostSignIn.addSubtitle(for: .chatGPT) == AskAICopy.addChatGPTSubtitle)
        #expect(lostSignIn.addSubtitle(for: .openAIKey) == AskAICopy.addReplacesChatGPT)

        #expect(AskAccountMethod.allCases.map { slots().addSubtitle(for: $0) }
            == AskAccountMethod.allCases.map(\.subtitle))
    }

    @Test("Each way belongs to its provider and its kind of sign-in")
    func methods() {
        #expect(AskAccountMethod.allCases.map(\.kind) == [.openAI, .openAI, .anthropic, .openAICompatible])
        #expect(AskAccountMethod.allCases.map(\.authMethod) == [.chatGPTOAuth, .apiKey, .apiKey, .noKey])
        #expect(AskAccountMethod.allCases.map(\.title)
            == [
                AskAICopy.addChatGPTTitle, AskAICopy.addOpenAIKeyTitle,
                AskAICopy.addAnthropicKeyTitle, AskAICopy.addCustomServerTitle,
            ])
        #expect(Set(AskAccountMethod.allCases.map(\.identifier)).count == 4)
    }
}
