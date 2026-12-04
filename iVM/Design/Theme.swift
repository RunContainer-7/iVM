import SwiftUI

/// iVM's visual language: graphite surfaces, one mint accent, monospaced
/// machine text. Everything is derived from the system palette so it holds up
/// in light and dark without a pile of overrides.
enum Theme {
    static let mint = Color(red: 0.34, green: 0.94, blue: 0.72)
    static let mintDeep = Color(red: 0.05, green: 0.51, blue: 0.40)

    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let field = Color(uiColor: .tertiarySystemFill)

    static let consoleBackground = Color(red: 0.035, green: 0.043, blue: 0.050)
    static let consoleChrome = Color(red: 0.070, green: 0.083, blue: 0.094)
    static let consoleText = Color(red: 0.79, green: 0.96, blue: 0.89)
    static let consoleDim = Color(red: 0.36, green: 0.53, blue: 0.48)

    static let radius: CGFloat = 22
    static let inset: CGFloat = 18

    /// Deterministic per-machine palette, so every machine keeps its colour.
    private static let washes: [[Color]] = [
        [Color(red: 0.36, green: 0.94, blue: 0.72), Color(red: 0.09, green: 0.47, blue: 0.45)],
        [Color(red: 0.44, green: 0.80, blue: 0.98), Color(red: 0.16, green: 0.36, blue: 0.72)],
        [Color(red: 0.85, green: 0.75, blue: 0.99), Color(red: 0.42, green: 0.30, blue: 0.72)],
        [Color(red: 0.99, green: 0.82, blue: 0.55), Color(red: 0.72, green: 0.44, blue: 0.16)],
    ]

    static func wash(for id: UUID) -> [Color] {
        washes[Int(id.uuid.1) % washes.count]
    }

    static func tint(for id: UUID) -> Color {
        wash(for: id).first ?? mint
    }
}

extension View {
    /// The rounded, softly shadowed surface used by cards and panels.
    func cardSurface() -> some View {
        self
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.055), lineWidth: 1)
            )
    }
}
