import SwiftUI

/// Small non-blocking banner shown over the current screen while the session
/// resumes its seat after the connection dropped (#41).
struct ReconnectingBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("Reconnecting…")
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: Capsule())
        .shadow(radius: 4, y: 2)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reconnecting to the game")
        .accessibilityIdentifier("reconnecting.banner")
    }
}

#Preview {
    ReconnectingBanner()
}
