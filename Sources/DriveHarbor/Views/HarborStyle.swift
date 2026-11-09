import SwiftUI

/// Single home for harbor colours and the shared chip / capacity components.
/// No view file outside this one may carry a Color.teal literal.
enum HarborStyle {
    static let accent = Color.teal
    static let warning = Color.orange
    static let danger = Color.red
    static let info = Color.blue
    static let neutral = Color.secondary
}

extension DrivePresentation.ChipKind {
    var tint: Color {
        switch self {
        case .success: return HarborStyle.accent
        case .warning: return HarborStyle.warning
        case .danger: return HarborStyle.danger
        case .info: return HarborStyle.info
        case .neutral: return HarborStyle.neutral
        }
    }

    var systemImage: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "xmark.octagon.fill"
        case .info: return "arrow.triangle.2.circlepath"
        case .neutral: return "circle.fill"
        }
    }
}

/// State chip: text plus symbol, so the state never relies on colour alone.
struct HarborChip: View {
    let text: String
    let kind: DrivePresentation.ChipKind

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: kind.systemImage)
                .font(.system(size: 8, weight: .bold))
            Text(text)
                .font(.caption2.weight(.semibold))
                .fixedSize()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(kind.tint.opacity(0.14), in: Capsule())
        .foregroundStyle(kind.tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// Used-space capsule extracted from the original DriveGlyph fill logic;
/// the fill flips to the warning tint above the 0.9 threshold.
struct HarborCapacityBar: View {
    let used: Double?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.2))
                if let used {
                    Capsule().fill(
                        DrivePresentation.exceedsCapacityWarning(used)
                            ? HarborStyle.warning
                            : HarborStyle.accent
                    )
                    .frame(width: geometry.size.width * used)
                }
            }
        }
    }
}
