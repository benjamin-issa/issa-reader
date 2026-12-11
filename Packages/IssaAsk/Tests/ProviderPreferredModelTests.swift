import Foundation
import Testing

@testable import IssaAsk

/// Which model a new connection starts on.
///
/// A decision a reader meets once, on the page that connects their account,
/// and gets no second look at: the page ticks a model for them, and the
/// button under it stores that model for every question after.
@Suite("The model a connection starts on")
struct ProviderPreferredModelTests {
    private func model(_ id: String, created: TimeInterval? = nil) -> ProviderModel {
        ProviderModel(
            id: id, displayName: id, contextSize: 1_000_000,
            created: created.map(Date.init(timeIntervalSince1970:)),
        )
    }

    private func preferred(_ ids: [String], kind: ProviderKind = .openAI) -> String? {
        kind.preferredModel(among: ids.map { model($0) })?.id
    }

    // MARK: - OpenAI: the newest Terra

    /// The feedback this answers: Terra answers nearly as well as Sol and
    /// costs the reader a fraction of it, so it is where a connection starts.
    @Test("OpenAI starts on Terra, wherever the account lists it")
    func terraOverSol() {
        #expect(preferred(["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6-luna"]) == "gpt-6.1-terra")
        #expect(preferred(["gpt-6.1-terra", "gpt-6.2-sol"]) == "gpt-6.1-terra")
    }

    /// Compared as text, 6.9 beats 6.10, and the default would stay a release
    /// behind from the tenth minor version on.
    @Test("the newest Terra is the highest version, read as numbers")
    func versionsCompareNumerically() {
        #expect(preferred(["gpt-6.9-terra", "gpt-6.10-terra", "gpt-6.2-sol"]) == "gpt-6.10-terra")
        #expect(preferred(["gpt-6.10-terra", "gpt-6.9-terra"]) == "gpt-6.10-terra")
        // The major version before the minor one.
        #expect(preferred(["gpt-6.12-terra", "gpt-7-terra", "gpt-5.99-terra"]) == "gpt-7-terra")
        #expect(preferred(["gpt-10.1-terra", "gpt-9.9-terra"]) == "gpt-10.1-terra")
        // A version with no minor part is that version's ".0".
        #expect(preferred(["gpt-7-terra", "gpt-7.1-terra"]) == "gpt-7.1-terra")
    }

    /// The version decides before any date does: an older family re-released
    /// last week is not the newest Terra.
    @Test("the version outranks the release date")
    func versionBeforeDate() {
        let models = [
            model("gpt-5.6-terra", created: 1_795_000_000),
            model("gpt-6.1-terra", created: 1_785_000_000),
        ]
        #expect(ProviderKind.openAI.preferredModel(among: models)?.id == "gpt-6.1-terra")
    }

    /// Two builds of one version: the family's own id is the one the study
    /// ran, so it is taken before a dated copy of it, and between two dated
    /// copies the later release wins.
    @Test("within one version, the plain id, then the later release")
    func sameVersionTieBreaks() {
        let withPlain = [
            model("gpt-6.1-terra-2026-11-20", created: 1_795_000_000),
            model("gpt-6.1-terra", created: 1_785_000_000),
        ]
        #expect(ProviderKind.openAI.preferredModel(among: withPlain)?.id == "gpt-6.1-terra")

        let datedOnly = [
            model("gpt-6.1-terra-2026-08-07", created: 1_785_000_000),
            model("gpt-6.1-terra-2026-11-20", created: 1_795_000_000),
        ]
        #expect(ProviderKind.openAI.preferredModel(among: datedOnly)?.id == "gpt-6.1-terra-2026-11-20")

        // No dates at all, as a ChatGPT plan lists them: the first listed.
        #expect(preferred(["gpt-6.1-terra-preview", "gpt-6.1-terra-2026-08-07"]) == "gpt-6.1-terra-preview")
    }

    /// A ChatGPT plan's list has no dates. The version alone finds the model.
    @Test("a plan's list, which has no dates, still finds its newest Terra")
    func aPlanListWithoutDates() {
        let plan = ["gpt-6.2-astra", "gpt-5.6-terra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"]
        #expect(plan.map { model($0) }.allSatisfy { $0.created == nil })
        #expect(preferred(plan) == "gpt-6.1-terra")
    }

    @Test("an account with no Terra starts on Sol, and with neither on the first listed")
    func noTerra() {
        #expect(preferred(["gpt-6-luna", "gpt-6.2-sol", "gpt-6.2-astra"]) == "gpt-6.2-sol")
        #expect(preferred(["gpt-6-luna", "gpt-6.2-astra"]) == "gpt-6-luna")
        #expect(preferred([]) == nil)
    }

    /// The word alone does not make a Terra. A reader's own fine-tune names
    /// the family it was made from and is not a model to choose for them.
    @Test("only the family's own ids count as Terra", arguments: [
        ("gpt-6.1-terra", true),
        ("GPT-6.1-Terra", true),
        ("gpt-7-terra", true),
        ("gpt-6.1-terra-2026-08-07", true),
        ("ft:gpt-6.1-terra:acme::abc123", false),
        ("gpt-6.2-sol", false),
        ("gpt-terra", false),
        ("gpt-6.x-terra", false),
        ("gpt-6.-terra", false),
        ("gpt-6.1-subterra", false),
        ("terra-6.1", false),
        ("o4-terra", false),
    ])
    func whatCountsAsTerra(_ id: String, _ expected: Bool) {
        #expect((ProviderKind.terraVersion(of: id) != nil) == expected)
        // And never preferred over Sol when it does not count.
        if !expected, id != "gpt-6.2-sol" {
            #expect(preferred([id, "gpt-6.2-sol"]) == "gpt-6.2-sol")
        }
    }

    // MARK: - Anthropic: unchanged

    @Test("Anthropic still starts on Opus 5.5, or on the first model listed")
    func anthropicIsUnchanged() {
        #expect(preferred(["claude-haiku-5-5", "claude-opus-5-5"], kind: .anthropic) == "claude-opus-5-5")
        #expect(preferred(["claude-haiku-5-5", "claude-sonnet-5-5"], kind: .anthropic) == "claude-haiku-5-5")
        // Another provider's rule does not leak in.
        #expect(preferred(["claude-haiku-5-5", "gpt-6.1-terra"], kind: .anthropic) == "claude-haiku-5-5")
    }
}
