import SwiftUI

/// Placeholder root view. Real screens arrive in later issues (#11+).
///
/// In Debug builds, long-pressing the title opens ``DebugSettingsView``.
struct RootView: View {
    #if DEBUG
    @State private var isShowingDebugSettings = false
    #endif

    var body: some View {
        title
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if DEBUG
            .sheet(isPresented: $isShowingDebugSettings) {
                DebugSettingsView()
            }
            #endif
    }

    private var title: some View {
        Text("Chain of Command")
            .font(.largeTitle.bold())
            .accessibilityIdentifier("root.title")
            #if DEBUG
            .onLongPressGesture {
                isShowingDebugSettings = true
            }
            .accessibilityHint("Long-press to open debug settings")
            #endif
    }
}

#Preview {
    RootView()
}
