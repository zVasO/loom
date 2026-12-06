import LoomReviewQuest
import LoomUI
import SwiftUI

/// The diff's layout, one choice for the whole app: the Review tab, the
/// Quests' code cards and the Git tab read the same stored value, so a flip
/// in one shows in the others.
enum DiffLayout {
    /// true: unified (one full-width column); false: split (old | new).
    static let unifiedKey = "loom.diff.unified"
}

/// "Unified | Split" above a diff: the fleet filter's well (2 pt inset,
/// 22 pt segments), an icon before each word — the same look as the
/// session's "Terminal | Chat".
struct DiffLayoutToggle: View {
    @Binding var unified: Bool

    var body: some View {
        HStack(spacing: DefaultTheme.space(2)) {
            Segment(title: "Unified", systemImage: "list.bullet.rectangle", isOn: unified) {
                unified = true
            }
            .help("Unified: one column, every line full width")
            Segment(title: "Split", systemImage: "rectangle.split.2x1", isOn: !unified) {
                unified = false
            }
            .help("Side by side: the old version on the left, the new one on the right")
        }
        .padding(DefaultTheme.space(2))
        .background(DefaultTheme.background, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line, lineWidth: 1))
        .fixedSize()
    }

    private struct Segment: View {
        let title: String
        let systemImage: String
        let isOn: Bool
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: DefaultTheme.space(5)) {
                    AppIcon(systemImage, size: 12)
                    Text(title.uppercased())
                        .themeFont(size: 11, weight: .medium, design: .monospaced, tracking: 0.55)
                }
                .foregroundStyle(isOn || hovered ? DefaultTheme.primaryText : DefaultTheme.mutedText)
                .padding(.horizontal, DefaultTheme.space(8))
                .frame(height: DefaultTheme.size(22))
                .background(isOn ? DefaultTheme.surfaceRaised : .clear, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(4)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(4))
                    .strokeBorder(isOn ? DefaultTheme.line2 : .clear, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(.hover, value: hovered)
            .animation(.hover, value: isOn)
        }
    }
}

extension QuestScreen {
    /// The quest screens that show code cards — the ones the layout
    /// toggle sits above.
    var showsCode: Bool {
        switch self {
        case .round, .boss: return true
        case .mission, .prediction, .quick, .verdict, .debrief: return false
        }
    }
}
