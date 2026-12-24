import SwiftUI

/// iOS 26 使用原生 Liquid Glass；iOS 17–25 使用 SwiftUI Material + 渐变描边兼容。
struct GlassSurface: ViewModifier {
    var cornerRadius: CGFloat = AppTheme.cardRadius

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            legacySurface(content)
        }
        #else
        legacySurface(content)
        #endif
    }

    @ViewBuilder
    private func legacySurface(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(AppTheme.separator.opacity(0.45), lineWidth: 0.5)
            )
    }
}

extension View {
    func glassSurface(cornerRadius: CGFloat = AppTheme.cardRadius) -> some View {
        modifier(GlassSurface(cornerRadius: cornerRadius))
    }
}
