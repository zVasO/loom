import SwiftUI
import LoomUI

/// A question asked often enough to be a click: the Review selection bar and
/// a Quest round both offer them, so explaining code takes one click and no
/// typing. Each sends at once; the free field stays for anything else.
struct AskPreset: Identifiable, Hashable {
    let title: String
    /// What the session receives.
    let prompt: String
    var id: String { title }

    /// About lines of a diff, in Review and in a Quest round.
    static let lines: [AskPreset] = [
        AskPreset(title: "Why this change?",
                  prompt: "Why was this changed? What did the code do before, and what does it do now?"),
        AskPreset(title: "What could break?",
                  prompt: "What could break with these lines: edge cases, callers, concurrency, errors?"),
        AskPreset(title: "How to test it?",
                  prompt: "How would you test these lines? Which cases matter most?"),
        AskPreset(title: "Simpler?",
                  prompt: "Is there a simpler or safer way to write this?"),
    ]

    /// About a whole Quest round, once it is answered (or has no question).
    static func round(hasQuestion: Bool) -> [AskPreset] {
        var presets = [AskPreset(title: "Explain this round",
                                 prompt: "Explain this round: what the code does, what the question was "
                                     + "testing, and the lines that matter.")]
        if hasQuestion {
            presets.append(AskPreset(title: "Why that answer?",
                                     prompt: "Why is the expected answer right, and why are the other options wrong? "
                                         + "Point to the lines."))
        }
        presets += [
            AskPreset(title: "What could break?",
                      prompt: "What could break in this round's code: edge cases, callers, errors?"),
            AskPreset(title: "How to test it?",
                      prompt: "How would you test this round's code? Which cases matter most?"),
        ]
        return presets
    }
}

/// A row of preset questions, as small capsules — short titles, so four
/// fit the Review bar and a Quest card on one line.
struct AskPresetChips: View {
    let presets: [AskPreset]
    let onPick: (AskPreset) -> Void

    var body: some View {
        HStack(spacing: DefaultTheme.space(6)) {
            ForEach(presets) { preset in
                AskPresetChip(title: preset.title) { onPick(preset) }
            }
        }
    }
}

private struct AskPresetChip: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .themeFont(size: 11, weight: .medium)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(hovered ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
                .padding(.horizontal, DefaultTheme.space(9))
                .frame(height: DefaultTheme.size(22))
                .background(hovered ? DefaultTheme.surfaceRaised : DefaultTheme.wash, in: Capsule())
                .overlay(Capsule().strokeBorder(DefaultTheme.line2, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
