// Copyright (c) 2026 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// Brave Duo: uBlock Origin's scriptlets (what most YouTube rules call), built on the phone the
/// way Brave's component packager builds them, so they stay current without anyone updating them.
///
/// Brave's packager (brave/brave-core-crx-packager, `generateResources`) imports
/// `src/js/resources/scriptlets.js` from the brave/uBlock commit it pins, and for each entry of
/// `builtinScriptlets` ships `{ name, aliases, kind, content: base64(fn.toString()), dependencies }`.
/// This does the same: it reads the pinned commit, downloads that module and everything it
/// imports, evaluates it in a throwaway web view (no network, no Brave scripts), and converts it.
@MainActor final class DuoUBlockScriptlets: NSObject {
  private static let pinURL = URL(
    string: "https://api.github.com/repos/brave/brave-core-crx-packager/contents/submodules/uBlock"
  )!
  private static let entry = "src/js/resources/scriptlets.js"
  private static let scheme = "duo-ubo"

  /// Brave's scriptlet resources as JSON objects, ready to add to `resources.json`.
  static func fetch() async throws -> [[String: Any]] {
    let commit = (try? await pinnedCommit()) ?? "master"
    let files = try await downloadModules(commit: commit)
    let raw = try await evaluate(files)
    let scriptlets: [[String: Any]] = raw.compactMap { item in
      guard let name = item["name"] as? String, let fn = item["fn"] as? String else { return nil }
      return [
        "name": name,
        "aliases": item["aliases"] as? [String] ?? [],
        "kind": ["mime": "application/javascript"],
        "content": Data(fn.utf8).base64EncodedString(),
        "dependencies": item["dependencies"] as? [String] ?? [],
      ]
    }
    // uBO has ~150; anything far below means something went wrong.
    guard scriptlets.count >= 50 else { throw URLError(.cannotParseResponse) }
    return scriptlets
  }

  // MARK: - Download

  private static func pinnedCommit() async throws -> String {
    struct Pin: Decodable { let sha: String }
    var request = URLRequest(url: pinURL)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.timeoutInterval = 30
    let (data, _) = try await URLSession.shared.data(for: request)
    return try JSONDecoder().decode(Pin.self, from: data).sha
  }

  /// `scriptlets.js` and every module it imports (relative imports only), keyed by repo path.
  private static func downloadModules(commit: String) async throws -> [String: Data] {
    let base = URL(string: "https://raw.githubusercontent.com/brave/uBlock/\(commit)/")!
    var files: [String: Data] = [:]
    var queue = [entry]
    while let path = queue.popLast() {
      guard files[path] == nil else { continue }
      guard files.count < 300 else { throw URLError(.dataLengthExceedsMaximum) }
      var request = URLRequest(url: base.appending(path: path))
      request.timeoutInterval = 30
      let (data, response) = try await URLSession.shared.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw URLError(.badServerResponse)
      }
      files[path] = data
      for specifier in imports(in: String(decoding: data, as: UTF8.self)) {
        let fake = URL(string: "https://x/\(path)")!
        guard let resolved = URL(string: specifier, relativeTo: fake)?.absoluteURL.path else {
          continue
        }
        queue.append(String(resolved.dropFirst()))
      }
    }
    return files
  }

  /// Relative specifiers of `import … from './x.js'`, `export … from './x.js'` and `import './x.js'`.
  private static func imports(in source: String) -> [String] {
    let pattern = #"(?:\bfrom\s*|\bimport\s*)['"](\.{1,2}/[^'"]+)['"]"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(source.startIndex..., in: source)
    return regex.matches(in: source, range: range).compactMap { match in
      Range(match.range(at: 1), in: source).map { String(source[$0]) }
    }
  }

  // MARK: - Evaluate

  private static func evaluate(_ files: [String: Data]) async throws -> [[String: Any]] {
    let handler = ModuleSchemeHandler(files: files)
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.setURLSchemeHandler(handler, forURLScheme: scheme)
    let webView = WKWebView(frame: .zero, configuration: configuration)
    let loader = PageLoader()
    webView.navigationDelegate = loader
    try await loader.load(URL(string: "\(scheme)://ubo/index.html")!, in: webView)

    let script = """
      const { builtinScriptlets } = await import('./\(entry)');
      return JSON.stringify(builtinScriptlets.map(s => ({
        name: s.name, aliases: s.aliases ?? [], dependencies: s.dependencies ?? [],
        fn: s.fn.toString()
      })));
      """
    let result = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    guard let json = result as? String,
      let array = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
    else { throw URLError(.cannotParseResponse) }
    return array
  }

  /// Serves the downloaded modules (and a blank page) to the throwaway web view.
  private final class ModuleSchemeHandler: NSObject, WKURLSchemeHandler {
    let files: [String: Data]
    init(files: [String: Data]) { self.files = files }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
      guard let url = task.request.url else { return }
      let path = String(url.path.dropFirst())
      let body: Data
      let mime: String
      if path == "index.html" {
        body = Data("<!doctype html><title>uBO</title>".utf8)
        mime = "text/html"
      } else if let data = files[path] {
        body = data
        mime = "text/javascript"
      } else {
        task.didFailWithError(URLError(.fileDoesNotExist))
        return
      }
      task.didReceive(
        HTTPURLResponse(
          url: url,
          statusCode: 200,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "\(mime); charset=utf-8"]
        )!
      )
      task.didReceive(body)
      task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
  }

  private final class PageLoader: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, any Error>?

    func load(_ url: URL, in webView: WKWebView) async throws {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        webView.load(URLRequest(url: url))
      }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      continuation?.resume()
      continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
      continuation?.resume(throwing: error)
      continuation = nil
    }

    func webView(
      _ webView: WKWebView,
      didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: any Error
    ) {
      continuation?.resume(throwing: error)
      continuation = nil
    }
  }
}
