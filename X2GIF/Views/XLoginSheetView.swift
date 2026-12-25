import SwiftUI
import WebKit

struct XLoginSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var isSignedIn: Bool
    var onSignOut: () -> Void

    @State private var statusMessage: String = "登录后可解析私密账号或年龄受限的 X 推文（凭据仅保存在本机）。"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: isSignedIn ? "checkmark.shield.fill" : "lock.shield")
                        .foregroundStyle(isSignedIn ? .green : .secondary)
                    Text(isSignedIn ? "已登录 X 账号，可直接解析受保护 / 年龄受限推文。" : statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isSignedIn {
                        Button("退出登录", role: .destructive) {
                            onSignOut()
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)

                Divider()

                XLoginWebView { signedIn in
                    if signedIn {
                        isSignedIn = true
                    }
                }
            }
            .navigationTitle("X 账号登录")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 620)
        #endif
    }
}

#if os(iOS)
private struct XLoginWebView: UIViewRepresentable {
    let onAuthStatusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onAuthStatusChange: onAuthStatusChange)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: URL(string: "https://x.com/i/flow/login")!))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onAuthStatusChange: (Bool) -> Void

        init(onAuthStatusChange: @escaping (Bool) -> Void) {
            self.onAuthStatusChange = onAuthStatusChange
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                let signedIn = await XWebSessionService.shared.isSignedIn()
                onAuthStatusChange(signedIn)
            }
        }
    }
}
#elseif os(macOS)
private struct XLoginWebView: NSViewRepresentable {
    let onAuthStatusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onAuthStatusChange: onAuthStatusChange)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: URL(string: "https://x.com/i/flow/login")!))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onAuthStatusChange: (Bool) -> Void

        init(onAuthStatusChange: @escaping (Bool) -> Void) {
            self.onAuthStatusChange = onAuthStatusChange
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                let signedIn = await XWebSessionService.shared.isSignedIn()
                onAuthStatusChange(signedIn)
            }
        }
    }
}
#endif
