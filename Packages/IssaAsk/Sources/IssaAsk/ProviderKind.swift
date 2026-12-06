import Foundation

/// An AI provider a reader can register their own key for, in Settings ›
/// Ask AI.
///
/// Never a default and never the mainstream path: a reader who adds a key has
/// chosen to send their questions, and the passages of the book needed to
/// answer them, to that company under their own account. Everything the app
/// says about it — the consent screen, the caption under the Ask field, the
/// origin pill — names the company, because that is who receives the text.
public enum ProviderKind: String, Sendable, Hashable, Codable, CaseIterable {
    case anthropic
    case openAI = "openai"

    /// The company, as a reader knows it.
    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        }
    }

    /// Where the key is made, in words rather than a link: a key needs credit
    /// bought from the provider, and the app does not point at a purchase.
    public var keyInstructions: String {
        switch self {
        case .anthropic:
            "Create a key in the Claude Console, under API keys. Questions you ask are billed to that account."
        case .openAI:
            "Create a key on the OpenAI platform, under API keys. Questions you ask are billed to that account."
        }
    }

    /// The provider's privacy policy, linked from the consent screen. What the
    /// provider does with what it is sent is its own to say, so the app links
    /// to the policy rather than restating it.
    public var privacyPolicyURL: URL {
        switch self {
        case .anthropic: URL(string: "https://www.anthropic.com/legal/privacy")!
        case .openAI: URL(string: "https://openai.com/policies/privacy-policy/")!
        }
    }

    /// The API's root.
    var baseURL: URL {
        switch self {
        case .anthropic: URL(string: "https://api.anthropic.com/v1/")!
        case .openAI: URL(string: "https://api.openai.com/v1/")!
        }
    }

    /// The model a new connection starts on, out of those the account lists.
    ///
    /// Anthropic's is its best in the 1.8.0 study (Claude Opus 5.5, 94% on 144
    /// questions from the reader's library), when the key can use it.
    ///
    /// OpenAI's was that study's best too (GPT-6.2 Sol, 97%), and is now the
    /// newest Terra the account lists. Testers found Terra answers nearly as
    /// well as Sol at a fraction of the cost, and the cost is the reader's:
    /// questions are billed to their own account or counted against their
    /// plan. "The newest" rather than one id, so the default moves with the
    /// family instead of waiting for a release of the app; an account with no
    /// Terra keeps the old preference, Sol.
    ///
    /// The first model listed when none of those is there. One rule for a
    /// ChatGPT plan and an API key, and one place for it: the list is ordered
    /// by this (`ProviderCatalog`) and the screen preselects by it, and the
    /// two disagreeing is a row at the top that is not the one ticked.
    ///
    /// Only for a connection being made. A reader already connected keeps the
    /// model stored with their account.
    ///
    /// - Returns: nil only when `models` is empty.
    public func preferredModel(among models: [ProviderModel]) -> ProviderModel? {
        switch self {
        case .anthropic:
            models.first { $0.id == "claude-opus-5-5" } ?? models.first
        case .openAI:
            Self.newestTerra(among: models)
                ?? models.first { $0.id == "gpt-6.2-sol" }
                ?? models.first
        }
    }

    /// The newest of OpenAI's Terra models in a list, or nil when it has none.
    ///
    /// By the version in the id first, compared as numbers: 6.10 is newer than
    /// 6.9, and as text it is older. Then the family's own id before a variant
    /// of it (a dated snapshot, a preview), since that id is the one the study
    /// ran. Then the release date where the list gives one, which a ChatGPT
    /// plan's does not. Then the order listed, so the same list always gives
    /// the same answer.
    static func newestTerra(among models: [ProviderModel]) -> ProviderModel? {
        let candidates = models.enumerated().compactMap { offset, model in
            terraVersion(of: model.id).map { (offset: offset, model: model, terra: $0) }
        }
        return candidates.min { lhs, rhs in
            if isNewer(lhs.terra.version, than: rhs.terra.version) { return true }
            if isNewer(rhs.terra.version, than: lhs.terra.version) { return false }
            if lhs.terra.isVariant != rhs.terra.isVariant { return rhs.terra.isVariant }
            switch (lhs.model.created, rhs.model.created) {
            case let (l?, r?) where l != r: return l > r
            default: return lhs.offset < rhs.offset
            }
        }?.model
    }

    /// The version a Terra's id names, or nil when the id is not a Terra's.
    ///
    /// `gpt-6.1-terra` is 6.1; `gpt-7-terra` is 7; `gpt-6.1-terra-2026-08-07`
    /// is 6.1 and a variant. Strict about the shape: a reader's fine-tune
    /// (`ft:gpt-6.1-terra:…`) names the family and is not a model to choose
    /// for them, and an id with the word somewhere else in it is some other
    /// model.
    static func terraVersion(of id: String) -> (version: [Int], isVariant: Bool)? {
        let lower = id.lowercased()
        guard lower.hasPrefix("gpt-") else { return nil }
        let parts = lower.dropFirst(4).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[1] == "terra" else { return nil }
        let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        var version: [Int] = []
        for number in numbers {
            guard !number.isEmpty, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber),
                  let value = Int(number)
            else { return nil }
            version.append(value)
        }
        return (version, parts.count > 2)
    }

    /// Major, then minor, then whatever follows, each as a number; a part one
    /// id leaves out counts as zero, so 7 and 7.0 are the same version.
    private static func isNewer(_ lhs: [Int], than rhs: [Int]) -> Bool {
        for index in 0..<max(lhs.count, rhs.count) {
            let l = index < lhs.count ? lhs[index] : 0
            let r = index < rhs.count ? rhs[index] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Models the provider study measured with the app's prompts, marked
    /// "Tested" in the list a reader chooses from.
    public var testedModelIDs: Set<String> {
        switch self {
        case .anthropic: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
        case .openAI: ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6-luna"]
        }
    }
}

extension ProviderKind {
    /// The list a reader chooses a model from, laid out for this provider:
    /// see `ProviderModelGroups`.
    ///
    /// - Parameters:
    ///   - models: what the account lists, in the catalogue's order.
    ///   - chosen: the model ticked as the page opens: the one preselected
    ///     for a new connection, or the one stored with an account.
    public func modelGroups(
        for models: [ProviderModel], chosen: ProviderModel?,
    ) -> ProviderModelGroups {
        ProviderModelGroups(
            models: models, tested: testedModelIDs,
            preselectedID: preferredModel(among: models)?.id, chosenID: chosen?.id,
        )
    }
}

/// How the list a reader chooses a model from is laid out.
///
/// An account lists every model it may use, and for OpenAI that is dozens.
/// On the iPad's sheet the list filled the card and read as the whole page:
/// testers ticked a model and closed it, never reaching the button below that
/// connects. So the models the app was tested with are the list, and the rest
/// are one row, "Other models", that opens.
///
/// A value rather than a view's `filter`, because the three rules below are
/// each a way for a reader to lose sight of their own choice.
public struct ProviderModelGroups: Sendable, Equatable {
    /// The rows always in view: the tested models in the catalogue's order,
    /// the preselected one leading. Every model, when none is a tested one.
    public let shown: [ProviderModel]
    /// The rows under "Other models", in the catalogue's order. Empty when
    /// there is nothing to fold, and then the row is not drawn.
    public let others: [ProviderModel]
    /// Whether "Other models" opens already unfolded: only when the ticked
    /// model is inside it, which a closed row would hide.
    public let othersStartOpen: Bool

    /// - Parameters:
    ///   - models: what the account lists, in the catalogue's order.
    ///   - tested: the ids the provider study ran (`testedModelIDs`).
    ///   - preselectedID: the model a new connection starts on.
    ///   - chosenID: the model ticked as the page opens.
    public init(
        models: [ProviderModel], tested: Set<String>, preselectedID: String?, chosenID: String?,
    ) {
        var shown = models.filter { tested.contains($0.id) }
        // An account with none of the tested models has no short list to
        // offer: everything it has, as before, and no row that opens.
        guard !shown.isEmpty else {
            self.shown = models
            others = []
            othersStartOpen = false
            return
        }
        if let index = shown.firstIndex(where: { $0.id == preselectedID }), index > 0 {
            shown.insert(shown.remove(at: index), at: 0)
        }
        self.shown = shown
        others = models.filter { !tested.contains($0.id) }
        othersStartOpen = others.contains { $0.id == chosenID }
    }

    /// Whether this model is one of the folded ones, for the closed row to
    /// name it: a reader who folds the list over their choice still sees it.
    public func isAmongOthers(_ model: ProviderModel?) -> Bool {
        guard let model else { return false }
        return others.contains { $0.id == model.id }
    }
}

/// One model a reader's key can use, as the provider listed it.
///
/// Stored with the key's registration (not the key itself — that is in the
/// Keychain), so the app can say which model answered without asking the
/// provider again.
public struct ProviderModel: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    /// What the provider calls it, or a readable form of the id.
    public var displayName: String
    /// The whole window, as the provider reported it or as the app knows it.
    public var contextSize: Int
    /// When the provider released it, for newest-first ordering.
    public var created: Date?
    /// Whether the model takes an effort (Anthropic) or reasoning effort
    /// (OpenAI) setting. Sending one to a model that does not is a 400.
    public var supportsEffort: Bool

    public init(
        id: String, displayName: String, contextSize: Int, created: Date? = nil,
        supportsEffort: Bool = false,
    ) {
        self.id = id
        self.displayName = displayName
        self.contextSize = contextSize
        self.created = created
        self.supportsEffort = supportsEffort
    }
}
