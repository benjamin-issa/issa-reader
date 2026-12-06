import Foundation
import Testing

@testable import IssaAsk

/// How the list a model is chosen from is laid out: the tested models in
/// view, the rest folded under "Other models".
///
/// The view that draws it has no unit tests, and each rule here is a way for
/// a reader to lose sight of the model they are about to connect.
@Suite("The list a model is chosen from")
struct ProviderModelGroupsTests {
    private func model(_ id: String) -> ProviderModel {
        ProviderModel(id: id, displayName: id, contextSize: 1_000_000)
    }

    /// The account the page was built for: the four tested models, then a
    /// long tail of everything else OpenAI lets the key use.
    private var openAIList: [ProviderModel] {
        ["gpt-6.1-terra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-5.6-terra", "gpt-6-luna", "gpt-4.1-mini", "gpt-4o"]
            .map { model($0) }
    }

    @Test("the tested models are the list, in the catalogue's order, and the rest are folded")
    func testedFirstOthersFolded() {
        let groups = ProviderKind.openAI.modelGroups(for: openAIList, chosen: openAIList[0])
        #expect(groups.shown.map(\.id) == ["gpt-6.1-terra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6-luna"])
        #expect(groups.others.map(\.id) == ["gpt-5.6-terra", "gpt-4.1-mini", "gpt-4o"])
        #expect(!groups.othersStartOpen, "the choice is in view: nothing to unfold")
        // Every model is in exactly one place.
        #expect(Set(groups.shown.map(\.id)).isDisjoint(with: groups.others.map(\.id)))
        #expect(groups.shown.count + groups.others.count == openAIList.count)
    }

    /// The model connected can be one the app never tested: a reader chose it
    /// from the long list last month. Folded, the page would open with no
    /// tick anywhere on it.
    @Test("the fold opens when the model chosen is inside it", arguments: [
        ("gpt-4.1-mini", true),
        ("gpt-4o", true),
        ("gpt-5.6-terra", true),
        ("gpt-6-luna", false),
        ("gpt-6.2-sol", false),
    ])
    func othersOpenForAChoiceInside(_ chosenID: String, _ open: Bool) throws {
        let chosen = try #require(openAIList.first { $0.id == chosenID })
        let groups = ProviderKind.openAI.modelGroups(for: openAIList, chosen: chosen)
        #expect(groups.othersStartOpen == open)
        #expect(groups.isAmongOthers(chosen) == open)
    }

    @Test("nothing chosen, or a model the account no longer lists, leaves the fold closed")
    func othersStayClosedWithoutAChoice() {
        #expect(!ProviderKind.openAI.modelGroups(for: openAIList, chosen: nil).othersStartOpen)
        let gone = model("gpt-5-gone")
        let groups = ProviderKind.openAI.modelGroups(for: openAIList, chosen: gone)
        #expect(!groups.othersStartOpen)
        #expect(!groups.isAmongOthers(gone))
        #expect(!groups.isAmongOthers(nil))
    }

    @Test("an account with none of the tested models lists everything, with no fold")
    func noTestedModels() {
        let listed = ["gpt-5.6-terra", "gpt-4.1-mini", "gpt-4o"].map { model($0) }
        let groups = ProviderKind.openAI.modelGroups(for: listed, chosen: listed[0])
        #expect(groups.shown == listed)
        #expect(groups.others.isEmpty)
        #expect(!groups.othersStartOpen)
    }

    @Test("an account with only tested models has no fold either")
    func onlyTestedModels() {
        let listed = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"].map { model($0) }
        let groups = ProviderKind.anthropic.modelGroups(for: listed, chosen: listed[0])
        #expect(groups.shown == listed)
        #expect(groups.others.isEmpty)
    }

    /// The catalogue leads with the preselected model already. This holds the
    /// same when a list arrives in some other order: the row ticked as the
    /// page opens is the first row.
    @Test("the preselected model leads the tested ones, whatever order the list came in")
    func preselectedLeads() {
        let unordered = ["gpt-6.2-sol", "gpt-4o", "gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-astra"].map { model($0) }
        let groups = ProviderKind.openAI.modelGroups(for: unordered, chosen: nil)
        #expect(groups.shown.map(\.id) == ["gpt-6.1-terra", "gpt-6.2-sol", "gpt-6-luna", "gpt-6.2-astra"])
        #expect(groups.others.map(\.id) == ["gpt-4o"])
    }

    /// A Terra newer than any the app was tested with is still where a new
    /// connection starts. It is not a tested model, so it is not passed off as
    /// one: it is under "Other models", which opens for it.
    @Test("a newer Terra than the tested one is preselected, and found under the open fold")
    func untestedNewerTerra() throws {
        let listed = ["gpt-6.3-terra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-4o"].map { model($0) }
        let chosen = try #require(ProviderKind.openAI.preferredModel(among: listed))
        #expect(chosen.id == "gpt-6.3-terra")
        let groups = ProviderKind.openAI.modelGroups(for: listed, chosen: chosen)
        #expect(groups.shown.map(\.id) == ["gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"])
        #expect(groups.others.map(\.id) == ["gpt-6.3-terra", "gpt-4o"])
        #expect(groups.othersStartOpen)
    }
}
