import SwiftUI

@main
struct X2GIFApp: App {
    @State private var viewModel = X2GIFViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
        }
        #if os(macOS)
        .defaultSize(width: 560, height: 760)
        #endif
    }
}
