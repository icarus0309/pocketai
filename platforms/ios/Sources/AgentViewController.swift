import UIKit
import WebKit
import UniformTypeIdentifiers

private final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {
    private let root: URL
    private let files: [String: String] = ["index.html": "text/html", "pocketai.js": "application/javascript",
                                         "pocketai.css": "text/css", "THIRD-PARTY-NOTICES.txt": "text/plain"]
    init(root: URL) { self.root = root }
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        do {
            guard let url = urlSchemeTask.request.url, url.scheme == "pocketai", url.host == "ui" else {
                throw PocketError.message("Only bundled UI resources are available.")
            }
            let name = String(url.path.dropFirst())
            guard let mime = files[name], url.path == "/" + name else { throw PocketError.message("Unknown bundled resource.") }
            var data = try Data(contentsOf: root.appendingPathComponent(name))
            if name == "index.html", let html = String(data: data, encoding: .utf8) {
                let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src pocketai:; style-src pocketai:; img-src data: pocketai:; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'\">"
                data = Data(html.replacingOccurrences(of: "<head>", with: "<head>" + csp).utf8)
            }
            urlSchemeTask.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: "utf-8"))
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch { urlSchemeTask.didFailWithError(error) }
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: AgentViewController?
    init(_ owner: AgentViewController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}

final class AgentViewController: UIViewController, WKNavigationDelegate, UIDocumentPickerDelegate {
    private let host: PocketAIHost
    private var web: WKWebView!
    private var pendingImport = ""
    private var backendChoice = "cpu"

    init(host: PocketAIHost) { self.host = host; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("Use init(host:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "口袋 AI · Pi"
        view.backgroundColor = .systemBackground
        configureMenu()
        guard let ui = Bundle.main.url(forResource: "SharedUI", withExtension: nil) else {
            show("共享界面未打包。请执行 scripts/ios/build.sh。"); return
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(WeakMessageHandler(self), name: "pocketai")
        configuration.setURLSchemeHandler(BundleSchemeHandler(root: ui), forURLScheme: "pocketai")
        web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        web.load(URLRequest(url: URL(string: "pocketai://ui/index.html")!))
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.name == "pocketai", message.frameInfo.isMainFrame,
              let origin = message.frameInfo.request.url,
              origin.scheme == "pocketai", origin.host == "ui", origin.path == "/index.html",
              let body = message.body as? [String: Any],
              let id = body["id"] as? String, id.range(of: "^[A-Za-z0-9._-]{1,128}$", options: .regularExpression) != nil,
              let method = body["method"] as? String,
              let data = try? JSONSerialization.data(withJSONObject: body), data.count <= 1024 * 1024 else { return }
        let payload = body["payload"] as? [String: Any] ?? [:]
        host.handle(method: method, payload: payload) { [weak self] result in
            let envelope: [String: Any]
            switch result {
            case .success(let value): envelope = ["result": value]
            case .failure(let error): envelope = ["error": error.localizedDescription]
            }
            DispatchQueue.main.async { self?.respond(id: id, envelope: envelope) }
        }
    }
    private func respond(id: String, envelope: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: [id, envelope], options: [.fragmentsAllowed]),
              let encoded = String(data: data, encoding: .utf8) else { return }
        // All strings, including model output, are serialized as JSON data.
        web?.evaluateJavaScript("window.PocketAIBridge && window.PocketAIBridge.resolve.apply(null, \(encoded));", completionHandler: nil)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        decisionHandler(url?.scheme == "pocketai" && url?.host == "ui" && url?.path == "/index.html" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { show(error.localizedDescription) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { host.stopAndRelease(); webView.reload() }

    private func configureMenu() {
        let imports: [UIMenuElement] = host.models.manifests.map { manifest in
            UIAction(title: "导入 \(manifest.name) 文件夹") { [weak self] _ in
                self?.pendingImport = manifest.modelId
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
                picker.delegate = self
                picker.allowsMultipleSelection = false
                self?.present(picker, animated: true)
            }
        }
        let cpu = UIAction(title: "CPU（默认）", state: backendChoice == "cpu" ? .on : .off) { [weak self] _ in self?.chooseBackend("cpu") }
        let metal = UIAction(title: "Metal GPU（待真机验证）", state: backendChoice == "metal" ? .on : .off) { [weak self] _ in self?.chooseBackend("metal") }
        let help = UIAction(title: "模型与离线使用说明") { [weak self] _ in
            self?.show("先在电脑下载仓库中锁定的 MNN 模型包，将包含七个运行文件的文件夹复制到 iPhone 的“文件”，再从此菜单导入。导入将校验完整 SHA-256。\n\nPi 对话、模型推理与 list/read/write 三个工具均在本机运行。工具仅能访问应用的 agent-workspace。\n\niOS 首版为文本 Agent，图片/视频、Metal 性能及真实机型兼容性尚待验证。前后台切换会请求停止推理。")
        }
        let menu = UIMenu(children: imports + [UIMenu(title: "推理后端", options: .singleSelection, children: [cpu, metal]), help])
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "模型", image: nil, primaryAction: nil, menu: menu)
    }
    private func chooseBackend(_ backend: String) {
        navigationItem.prompt = "等待本地推理结束后切换…"
        host.setBackend(backend) { [weak self] in
            self?.backendChoice = backend
            self?.navigationItem.prompt = nil
            self?.configureMenu()
            self?.web?.evaluateJavaScript("document.getElementById('refresh')?.click();", completionHandler: nil)
        }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let folder = urls.first, !pendingImport.isEmpty else { return }
        let id = pendingImport
        pendingImport = ""
        navigationItem.prompt = "正在校验 SHA-256 并导入模型…"
        navigationItem.rightBarButtonItem?.isEnabled = false
        host.importModel(from: folder, id: id) { [weak self] result in
            DispatchQueue.main.async {
                self?.navigationItem.prompt = nil
                self?.navigationItem.rightBarButtonItem?.isEnabled = true
                switch result {
                case .success:
                    self?.show("模型已完成完整校验，可离线使用。")
                    self?.web?.evaluateJavaScript("document.getElementById('refresh')?.click();", completionHandler: nil)
                case .failure(let error): self?.show(error.localizedDescription)
                }
            }
        }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { pendingImport = "" }
    private func show(_ message: String) {
        let alert = UIAlertController(title: "口袋 AI", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
