import SwiftUI
import WebKit
import ZReelCore

struct BrowserSpaceView: View {
    @Bindable var state: AppState
    @State private var urlInput: String = ""
    @State private var triggerReloadToken: UUID = UUID()

    var body: some View {
        VStack(spacing: 0) {
            browserTopBar

            HStack(spacing: 0) {
                MagnetSniffingWebView(
                    urlString: state.browserURLString,
                    reloadToken: triggerReloadToken,
                    onMagnetSniffed: { links, pageURL in
                        state.recordSniffedLinks(links, from: pageURL)
                    },
                    onMagnetClicked: { magnetURI in
                        state.playMagnetURI(magnetURI)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider().overlay(ZReelTheme.hairline)

                xrayRadarWing
                    .frame(width: 340)
            }
        }
        .onAppear {
            if urlInput.isEmpty { urlInput = state.browserURLString }
        }
    }

    private var isDoubanPage: Bool {
        state.browserURLString.localizedCaseInsensitiveContains("douban.com")
    }

    private var browserTopBar: some View {
        HStack(spacing: 10) {
            Button {
                triggerReloadToken = UUID()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(ZReelTheme.textMuted)
                TextField("输入影视站、豆瓣或 IMDb 地址...", text: $urlInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textPrimary)
                    .onSubmit {
                        let normalized = urlInput.contains("://") ? urlInput : "https://\(urlInput)"
                        state.browserURLString = normalized
                        urlInput = normalized
                        triggerReloadToken = UUID()
                    }

                HStack(spacing: 4) {
                    Image(systemName: "shield.lefthalf.filled")
                    Text("已拦截 \(state.blockedAdsCount)")
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ZReelTheme.doubanGreen)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(ZReelTheme.doubanGreen.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ZReelTheme.void, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairline, lineWidth: 1))

            if isDoubanPage {
                Button {
                    state.showToast("豆瓣协同同步：已复用当前浏览器会话准备同步片单与评分")
                } label: {
                    Label("同步豆瓣片单", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(ZReelTheme.void)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(ZReelTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ZReelTheme.hairline).frame(height: 1)
        }
    }

    private var xrayRadarWing: some View {
        VStack(spacing: 0) {
            HStack {
                Label("X 光磁力雷达 · \(state.sniffedMagnets.count) 条", systemImage: "scope")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Text("自动解析")
                    .font(.system(size: 10, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(ZReelTheme.doubanGreen.opacity(0.15), in: Capsule())
                    .foregroundStyle(ZReelTheme.doubanGreen)
            }
            .padding(12)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(state.sniffedMagnets) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(item.parsed.cleanTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(ZReelTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.parsed.resolution)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ZReelTheme.dolbySilver.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(ZReelTheme.dolbySilver)
                            }

                            Text("\(item.parsed.dynamicRange) · \(item.parsed.videoCodec) · \(item.parsed.audioCodec)\(item.parsed.hasZhSub ? " · 中字" : "")")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textSecondary)

                            HStack(spacing: 8) {
                                Button {
                                    state.playMagnetURI(item.uri)
                                } label: {
                                    Text("▶ 边下边播")
                                        .font(.system(size: 11.5, weight: .bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 7))
                                        .foregroundStyle(ZReelTheme.void)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    state.collectSniffedMagnet(item)
                                } label: {
                                    Text("★ 入库")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                                        .foregroundStyle(ZReelTheme.textPrimary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(11)
                        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                    }
                }
                .padding(12)
            }
        }
        .background(ZReelTheme.surface.opacity(0.96))
    }
}

struct MagnetSniffingWebView: NSViewRepresentable {
    let urlString: String
    let reloadToken: UUID
    let onMagnetSniffed: ([String], String) -> Void
    let onMagnetClicked: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onMagnetSniffed: onMagnetSniffed, onMagnetClicked: onMagnetClicked)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let scriptSource = """
        (function() {
            function scan() {
                const found = new Set();
                document.querySelectorAll('a[href^="magnet:?"]').forEach(a => found.add(a.href));
                const textMatches = (document.body ? document.body.innerText : '').match(/magnet:\\?xt=urn:btih:[a-zA-Z0-9]{32,40}[^\\s"'<>]*/g);
                if (textMatches) textMatches.forEach(m => found.add(m));
                if (found.size > 0 && window.webkit && window.webkit.messageHandlers.zreelSniffer) {
                    window.webkit.messageHandlers.zreelSniffer.postMessage({
                        links: Array.from(found),
                        pageURL: window.location.href
                    });
                }
            }
            window.addEventListener('load', scan);
            setTimeout(scan, 1200);
        })();
        """
        let userScript = WKUserScript(source: scriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(context.coordinator, name: "zreelSniffer")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.lastLoadedToken = reloadToken
        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastLoadedToken != reloadToken {
            context.coordinator.lastLoadedToken = reloadToken
            if let url = URL(string: urlString) {
                webView.load(URLRequest(url: url))
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let onMagnetSniffed: ([String], String) -> Void
        let onMagnetClicked: (String) -> Void
        var lastLoadedToken: UUID?

        init(onMagnetSniffed: @escaping ([String], String) -> Void, onMagnetClicked: @escaping (String) -> Void) {
            self.onMagnetSniffed = onMagnetSniffed
            self.onMagnetClicked = onMagnetClicked
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "zreelSniffer",
                  let dict = message.body as? [String: Any],
                  let links = dict["links"] as? [String]
            else { return }
            let pageURL = dict["pageURL"] as? String ?? ""
            DispatchQueue.main.async {
                self.onMagnetSniffed(links, pageURL)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url, url.scheme?.lowercased() == "magnet" {
                let uri = url.absoluteString
                DispatchQueue.main.async { self.onMagnetClicked(uri) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
