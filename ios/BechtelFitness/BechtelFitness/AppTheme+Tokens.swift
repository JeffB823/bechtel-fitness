import SwiftUI
import UIKit

extension AppTheme {
    struct PhoneCanvas {
        let shortSide: CGFloat
        let longSide: CGFloat

        static var current: PhoneCanvas {
            let bounds = UIScreen.main.bounds
            return PhoneCanvas(
                shortSide: min(bounds.width, bounds.height),
                longSide: max(bounds.width, bounds.height)
            )
        }

        var isProMaxOptimized: Bool {
            shortSide >= 430 && longSide >= 930
        }

        var horizontalPadding: CGFloat { isProMaxOptimized ? 22 : 18 }
        var sectionSpacing: CGFloat { isProMaxOptimized ? 20 : 18 }
        var topContentPadding: CGFloat { isProMaxOptimized ? 12 : 18 }
        var cardPadding: CGFloat { isProMaxOptimized ? 22 : 18 }
        var heroPadding: CGFloat { isProMaxOptimized ? 26 : 22 }
        var contentMaxWidth: CGFloat { isProMaxOptimized ? 560 : 520 }
        var liveContentMaxWidth: CGFloat { isProMaxOptimized ? 580 : 520 }
        var liveBottomPadding: CGFloat { isProMaxOptimized ? 136 : 116 }
        var heroTitleSize: CGFloat { isProMaxOptimized ? 38 : 34 }
        var liveExerciseTitleSize: CGFloat { isProMaxOptimized ? 34 : 30 }
        var restTimerSize: CGFloat { isProMaxOptimized ? 52 : 44 }
        var metricValueSize: CGFloat { isProMaxOptimized ? 27 : 24 }
        var inputValueSize: CGFloat { isProMaxOptimized ? 42 : 36 }
        var inputMinHeight: CGFloat { isProMaxOptimized ? 74 : 64 }
        var notesMinHeight: CGFloat { isProMaxOptimized ? 132 : 94 }
        var primaryActionHeight: CGFloat { isProMaxOptimized ? 60 : 56 }
        var secondaryActionHeight: CGFloat { isProMaxOptimized ? 48 : 44 }
        var summaryTileMinWidth: CGFloat { isProMaxOptimized ? 172 : 150 }
        var summaryTileMaxWidth: CGFloat { isProMaxOptimized ? 250 : 220 }
        var gridSpacing: CGFloat { isProMaxOptimized ? 14 : 12 }
    }

    enum Spacing {
        static let xs: CGFloat = 6
        static let s: CGFloat = 10
        static let m: CGFloat = 14
        static let l: CGFloat = 18
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let chip: CGFloat = 12
        static let row: CGFloat = 18
        static let card: CGFloat = 24
        static let hero: CGFloat = 32
    }

    enum Size {
        static let minTouch: CGFloat = 44
        static let restRing: CGFloat = 220
        static let restRingLine: CGFloat = 14
        static let restPill: CGFloat = 74
        static let icon: CGFloat = 64
        static let compactIcon: CGFloat = 44
        static let secondaryActionWidth: CGFloat = 112
    }

    enum TextOnDark {
        static let primary = Color.white
        static let secondary = Color.white.opacity(0.78)
        static let tertiary = Color.white.opacity(0.62)
        static let small = Color.white.opacity(0.74)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(AppTheme.navy)
            .frame(minHeight: AppTheme.Size.minTouch)
            .padding(.horizontal, AppTheme.Spacing.l)
            .background(AppTheme.gold.opacity(configuration.isPressed ? 0.82 : 1), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(minHeight: AppTheme.Size.minTouch)
            .padding(.horizontal, AppTheme.Spacing.l)
            .background(Color.white.opacity(configuration.isPressed ? 0.16 : 0.10), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(AppTheme.navy)
            .frame(minHeight: AppTheme.Size.minTouch)
            .padding(.horizontal, AppTheme.Spacing.l)
            .background(Color.clear, in: Capsule())
            .overlay {
                Capsule()
                    .stroke(AppTheme.navy.opacity(configuration.isPressed ? 0.45 : 0.25), lineWidth: 1)
            }
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
