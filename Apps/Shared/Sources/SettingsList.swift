import IssaUI
import SwiftUI

/// The container a settings screen's sections go in.
///
/// A `List` on the phone, the iPad and the television, on the paper ground.
/// On the Mac, the way the Mac's own settings windows are laid out (1.10.0):
/// a two-column form — each control's name right-aligned in a column of its
/// own, the controls lined up on one edge, each note in small type under what
/// it explains — on the window's paper, with nothing behind the rows.
///
/// Before 1.10.0 the Mac drew the phone's grouped list in a window: beige
/// bands behind every section header, white rows running from edge to edge,
/// and pop-ups in tinted capsules, which looked like a phone screen stretched
/// over a desk rather than a Mac window. Safari's settings were the model.
///
/// The form scrolls, because the window has a fixed size and Reading is
/// taller than it; a columns form does not scroll on its own.
struct SettingsList<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        #if os(macOS)
        ScrollView {
            Form { content }
                .formStyle(.columns)
                // The Mac's own pop-ups and push buttons, grey, as every other
                // settings window draws them: the scene's tangerine tint drew
                // each one as a tinted capsule. Checkboxes and the selected
                // segment still take the app's accent colour.
                .tint(nil)
                .frame(maxWidth: 600)
                .padding(.horizontal, Metrics.spacing32)
                .padding(.vertical, Metrics.spacing24)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.paper)
        #else
        List { content }
            .paperListBackground()
        #endif
    }
}

extension EnvironmentValues {
    /// Whether settings rows are laid out as the Mac's two-column form, whose
    /// names end in a colon ("Page turn:"), as a Mac settings window writes
    /// them. Set on the Mac's Settings window (`MacSettingsView`) only.
    @Entry var settingsColumnLabels = false
}

extension String {
    /// The name of a settings row, with the Mac form's colon where the row is
    /// in one (`EnvironmentValues.settingsColumnLabels`).
    func settingsLabel(_ columns: Bool) -> String {
        columns ? self + ":" : self
    }
}
