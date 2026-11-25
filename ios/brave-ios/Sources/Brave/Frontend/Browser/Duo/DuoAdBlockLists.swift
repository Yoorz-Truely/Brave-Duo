// Copyright (c) 2026 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import BraveShields
import CryptoKit
import Foundation
import os.log

/// Brave Duo: Brave's default ad-blocking, sourced from Brave's public repositories.
///
/// Official Brave builds receive their filter lists and scriptlet resources (what blocks YouTube
/// ads) through Brave's component updater, which requires a private Brave services key that
/// self-built apps don't have, so its requests fail with HTTP 403 and nothing is ever blocked.
///
/// Brave builds those components from public sources (brave/brave-core-crx-packager), and this
/// rebuilds them the same way:
/// - the catalog, `brave/adblock-resources/filter_lists/list_catalog.json`, says which lists are
///   on by default, which engine they use and which sources they're made of;
/// - each source is downloaded from Brave's mirror (`brave/adblock-lists-mirror`), then
///   pre-processed like the packager does (`!#if` directives, Brave-only scriptlets);
/// - the resources are uBlock Origin's resources and scriptlets (from the brave/uBlock commit the
///   packager pins; bundled in `Resources/`, made by `duo-tools/adblock-resources/generate.mjs`)
///   with Brave's own `dist/resources.json` (downloaded) in between, in the packager's order.
///   Without uBO's scriptlets most YouTube rules do nothing.
///
/// Each default-enabled list (plus the list for the device language, as Brave does) is handed to
/// Brave's own `AdBlockGroupsManager` exactly as the component updater would — so blocking
/// behaves like stock Brave. It only steps in while
/// Brave's own catalog is unavailable; if the component updater ever works, Brave's pipeline wins.
@MainActor final class DuoAdBlockLists {
  static let shared = DuoAdBlockLists()

  private static let log = Logger(subsystem: "com.brave-duo.app", category: "DuoAdBlockLists")
  private static let catalogURL = URL(
    string: "https://raw.githubusercontent.com/brave/adblock-resources/master/filter_lists/list_catalog.json"
  )!
  private static let resourcesURL = URL(
    string: "https://raw.githubusercontent.com/brave/adblock-resources/master/dist/resources.json"
  )!
  /// Same cadence as Brave's custom filter list refreshes.
  private static let refreshInterval: TimeInterval = 6 * 60 * 60
  /// Source lists as Brave's packager fetches them: md5 of the source URL.
  nonisolated private static let mirrorBase =
    "https://raw.githubusercontent.com/brave/adblock-lists-mirror/refs/heads/lists/lists/"
  private static let manifestKey = "duo.adblock.manifest.v2"

  /// One built filter list.
  struct List: Codable, Equatable {
    let componentId: String
    let title: String
    let isAlwaysAggressive: Bool
    let version: String
    let relativePath: String

    var source: GroupedAdBlockEngine.Source { .filterList(componentId: componentId) }
    var engineType: GroupedAdBlockEngine.EngineType { isAlwaysAggressive ? .aggressive : .standard }
  }

  private struct Manifest: Codable {
    var lists: [List] = []
    var resourcesRelativePath: String?
    var updatedAt: Date?
  }

  private var manifest: Manifest
  private var isRefreshing = false
  private var refreshTask: Task<Void, Never>?

  private init() {
    if let data = UserDefaults.standard.data(forKey: Self.manifestKey),
      let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
    {
      self.manifest = manifest
    } else {
      self.manifest = Manifest()
    }
  }

  // MARK: - Used by Brave's ad-block pipeline

  /// True while Brave's own filter list catalog is unavailable (so these lists are in use).
  var isActive: Bool {
    FilterListStorage.shared.filterLists.isEmpty && !manifest.lists.isEmpty
  }

  /// The sources for `engineType`, in catalog order.
  func sources(for engineType: GroupedAdBlockEngine.EngineType) -> [GroupedAdBlockEngine.Source] {
    guard isActive else { return [] }
    return manifest.lists.filter { $0.engineType == engineType }.map(\.source)
  }

  /// All of these lists are enabled (they're Brave's defaults).
  var enabledSources: [GroupedAdBlockEngine.Source] {
    guard isActive else { return [] }
    return manifest.lists.map(\.source)
  }

  /// The downloaded scriptlet resources, if any.
  nonisolated static func cachedResourcesURL() -> URL? {
    guard let data = UserDefaults.standard.data(forKey: manifestKey),
      let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
      let path = manifest.resourcesRelativePath,
      let folder = try? storageFolder()
    else { return nil }
    let url = folder.appending(path: path)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  // MARK: - Lifecycle

  /// Call once ad-blocking has launched: registers the cached lists, then refreshes when stale.
  func start() async {
    await registerCachedLists()
    let isStale = manifest.updatedAt.map { Date().timeIntervalSince($0) > Self.refreshInterval } ?? true
    if isStale || manifest.lists.isEmpty {
      await refresh()
    }
    // Keep them fresh while the app stays open.
    refreshTask?.cancel()
    refreshTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(Self.refreshInterval))
        if Task.isCancelled { return }
        await self?.refresh()
      }
    }
  }

  private func registerCachedLists() async {
    guard isActive, let folder = try? Self.storageFolder() else { return }
    if let resourcesURL = Self.cachedResourcesURL() {
      await AdBlockGroupsManager.shared.duoUseResources(fileURL: resourcesURL)
    }
    let fileInfos = manifest.lists.compactMap { list -> AdBlockEngineManager.FileInfo? in
      let url = folder.appending(path: list.relativePath)
      guard FileManager.default.fileExists(atPath: url.path) else { return nil }
      return fileInfo(for: list, at: url)
    }
    AdBlockGroupsManager.shared.update(fileInfos: fileInfos)
    AdBlockGroupsManager.shared.compileEnginesIfFilesAreReady()
  }

  /// Download the catalog, resources and every default list, then hand them to the engines.
  func refresh() async {
    // Brave's own pipeline is working: nothing to do.
    guard FilterListStorage.shared.filterLists.isEmpty, !isRefreshing else { return }
    isRefreshing = true
    defer { isRefreshing = false }

    do {
      let folder = try Self.storageFolder()
      let version = Self.makeVersion()

      // Resources first: Brave can't compile any engine without them.
      let scriptlets = await Self.uBlockScriptlets(in: folder)
      let resourcesData = try Self.assembleResources(
        brave: try await Self.download(Self.resourcesURL),
        scriptlets: scriptlets
      )
      let resourcesPath = "resources/\(version)/resources.json"
      try Self.write(resourcesData, to: folder.appending(path: resourcesPath))

      let catalogData = try await Self.download(Self.catalogURL)
      let entries = try JSONDecoder().decode([CatalogEntry].self, from: catalogData)
        .filter(\.isEnabledByDefaultOnIOS)

      var lists: [List] = []
      for entry in entries {
        guard let componentId = entry.componentId else { continue }
        let texts = await Self.downloadAll(entry.sources)
        // Like the packager: if a source can't be fetched, keep the previous build of the list.
        if texts.contains(where: { $0 == nil }),
          let previous = manifest.lists.first(where: { $0.componentId == componentId }),
          FileManager.default.fileExists(atPath: folder.appending(path: previous.relativePath).path)
        {
          lists.append(previous)
          continue
        }
        let processed = zip(texts, entry.sources).compactMap { text, source in
          text.map { Self.process($0, title: source.title ?? entry.title) }
        }
        guard !processed.isEmpty else { continue }
        let path = "lists/\(componentId)/\(version)/list.txt"
        try Self.write(Data(processed.joined(separator: "\n").utf8), to: folder.appending(path: path))
        lists.append(
          List(
            componentId: componentId,
            title: entry.title,
            isAlwaysAggressive: !(entry.firstPartyProtections ?? false),
            version: version,
            relativePath: path
          )
        )
      }
      guard !lists.isEmpty else { return }

      let oldManifest = manifest
      manifest = Manifest(lists: lists, resourcesRelativePath: resourcesPath, updatedAt: Date())
      if let data = try? JSONEncoder().encode(manifest) {
        UserDefaults.standard.set(data, forKey: Self.manifestKey)
      }

      await AdBlockGroupsManager.shared.duoUseResources(fileURL: folder.appending(path: resourcesPath))
      let fileInfos = lists.map { fileInfo(for: $0, at: folder.appending(path: $0.relativePath)) }
      AdBlockGroupsManager.shared.update(fileInfos: fileInfos)
      AdBlockGroupsManager.shared.compileEnginesIfFilesAreReady()
      Self.log.info("Updated \(lists.count) default filter lists (\(version))")

      Self.removeOldVersions(of: oldManifest, keeping: manifest, in: folder)
    } catch {
      Self.log.error("Refreshing default filter lists failed: \(error.localizedDescription)")
    }
  }

  private func fileInfo(for list: List, at url: URL) -> AdBlockEngineManager.FileInfo {
    AdBlockEngineManager.FileInfo(
      filterListInfo: GroupedAdBlockEngine.FilterListInfo(source: list.source, version: list.version),
      localFileURL: url
    )
  }

  // MARK: - Catalog

  private struct CatalogEntry: Decodable {
    struct Source: Decodable {
      let url: String
      let title: String?
    }
    struct Component: Decodable {
      let componentId: String?
      enum CodingKeys: String, CodingKey { case componentId = "component_id" }
    }
    let title: String
    let langs: [String]?
    let hidden: Bool?
    let defaultEnabled: Bool?
    let firstPartyProtections: Bool?
    let platforms: [String]?
    let listTextComponent: Component?
    let sources: [Source]

    enum CodingKeys: String, CodingKey {
      case title, langs, hidden, platforms, sources
      case defaultEnabled = "default_enabled"
      case firstPartyProtections = "first_party_protections"
      case listTextComponent = "list_text_component"
    }

    var componentId: String? { listTextComponent?.componentId }

    /// Brave's rule: hidden lists follow `default_enabled`; a list for the browser's language is
    /// turned on; otherwise `default_enabled` — limited to lists meant for iOS.
    var isEnabledByDefaultOnIOS: Bool {
      if let platforms, !platforms.isEmpty, !platforms.contains("IOS") { return false }
      if hidden == true { return defaultEnabled == true }
      if let code = Locale.current.language.languageCode?.identifier,
        langs?.contains(code) == true
      {
        return true
      }
      return defaultEnabled == true
    }
  }

  // MARK: - Files

  nonisolated private static func storageFolder() throws -> URL {
    let support = try FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    )
    let folder = support.appending(path: "BraveDuo/AdBlock", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private static func write(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: url, options: .atomic)
  }

  /// A numeric, increasing version (Brave compares versions numerically).
  private static func makeVersion() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMddHHmmss"
    formatter.timeZone = TimeZone(identifier: "UTC")
    return formatter.string(from: Date())
  }

  private static func download(_ url: URL) async throws -> Data {
    var request = URLRequest(url: url)
    request.timeoutInterval = 60
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
    return data
  }

  /// Downloads every source of a list, in order (nil where it failed). Like Brave's packager,
  /// from Brave's mirror of the source; the source's own URL is the fallback.
  private static func downloadAll(_ sources: [CatalogEntry.Source]) async -> [String?] {
    await withTaskGroup(of: (Int, String?).self) { group in
      for (index, source) in sources.enumerated() {
        group.addTask {
          let hash = Insecure.MD5.hash(data: Data(source.url.utf8))
            .map { String(format: "%02x", $0) }.joined()
          let candidates = [URL(string: mirrorBase + hash + ".txt"), URL(string: source.url)]
          for url in candidates.compactMap({ $0 }) {
            if let data = try? await download(url), let text = String(data: data, encoding: .utf8) {
              return (index, text)
            }
          }
          return (index, nil)
        }
      }
      var results = [String?](repeating: nil, count: sources.count)
      for await (index, text) in group {
        results[index] = text
      }
      return results
    }
  }

  // MARK: - Brave's packager steps (brave-core-crx-packager)

  /// uBO resources, Brave's resources, uBO scriptlets — `generateResources` in
  /// lib/adBlockRustUtils.js.
  private static func assembleResources(brave: Data, scriptlets: [Any]) throws -> Data {
    func array(_ data: Data) throws -> [Any] {
      guard let array = try JSONSerialization.jsonObject(with: data) as? [Any] else {
        throw URLError(.cannotParseResponse)
      }
      return array
    }
    func bundled(_ name: String) throws -> [Any] {
      guard let url = Bundle.module.url(forResource: name, withExtension: "json") else {
        throw CocoaError(.fileNoSuchFile)
      }
      return try array(Data(contentsOf: url))
    }
    let all = try bundled("ubo-resources") + array(brave) + scriptlets
    return try JSONSerialization.data(withJSONObject: all)
  }

  /// uBO's scriptlets from the commit Brave currently pins (built on the phone); if that fails,
  /// the last ones built, then the ones bundled with the app.
  private static func uBlockScriptlets(in folder: URL) async -> [Any] {
    let cache = folder.appending(path: "ubo/scriptlets.json")
    do {
      let scriptlets = try await DuoUBlockScriptlets.fetch()
      let data = try JSONSerialization.data(withJSONObject: scriptlets)
      try write(data, to: cache)
      log.info("Built \(scriptlets.count) uBlock Origin scriptlets")
      return scriptlets
    } catch {
      log.error("Building uBlock Origin scriptlets failed: \(error.localizedDescription)")
    }
    for url in [cache, Bundle.module.url(forResource: "ubo-scriptlets", withExtension: "json")] {
      if let url, let data = try? Data(contentsOf: url),
        let array = try? JSONSerialization.jsonObject(with: data) as? [Any], !array.isEmpty
      {
        return array
      }
    }
    return []
  }

  /// `!#if` conditions as the packager sets them (`IF_CONDITIONS`); unknown ones keep their block.
  private static let ifConditions: [String: Bool] = [
    "ext_ublock": true, "ext_devbuild": false, "env_devbuild": false, "env_chromium": true,
    "env_edge": false, "env_firefox": false, "env_legacy": false, "env_safari": false,
    "cap_html_filtering": false, "cap_user_stylesheet": true, "false": false, "ext_abp": false,
    "adguard": false, "adguard_app_android": false, "adguard_app_ios": false,
    "adguard_app_mac": false, "adguard_app_windows": false, "adguard_ext_android_cb": false,
    "adguard_ext_chromium": true, "adguard_ext_edge": false, "adguard_ext_firefox": false,
    "adguard_ext_opera": true, "adguard_ext_safari": false,
  ]

  /// `preprocess`, `removeIncompatibleRules` and `enforceBraveDirectives` from the packager.
  static func process(_ text: String, title: String) -> String {
    enum State { case normal, keep, drop, whatever }
    var stack: [State] = []
    let isBraveList = title.hasPrefix("Brave ") || title == "Experimental ad blocker"
    var output: [Substring] = []
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      let current = stack.last ?? .normal
      if line.hasPrefix("!#if ") {
        if current == .drop {
          stack.append(.drop)
          continue
        }
        var variable = line.dropFirst(5)
        let negate = variable.hasPrefix("!")
        if negate { variable = variable.dropFirst() }
        if let value = ifConditions[String(variable)] {
          stack.append((negate ? !value : value) ? .keep : .drop)
        } else {
          stack.append(.whatever)
        }
        continue
      }
      if line == "!#else" {
        if let top = stack.popLast() {
          stack.append(top == .whatever ? .whatever : top == .keep ? .drop : .keep)
        }
        continue
      }
      if line == "!#endif" {
        _ = stack.popLast()
        continue
      }
      if current == .drop { continue }
      if line.hasPrefix("/^dizipal\\d+\\.com$/##") { continue }
      if !isBraveList, line.contains("+js(brave-") { continue }
      output.append(rawLine)
    }
    return output.joined(separator: "\n")
  }

  private static func removeOldVersions(of old: Manifest, keeping new: Manifest, in folder: URL) {
    let keep = Set(new.lists.map(\.relativePath) + [new.resourcesRelativePath].compactMap { $0 })
    let stale = old.lists.map(\.relativePath) + [old.resourcesRelativePath].compactMap { $0 }
    for path in stale where !keep.contains(path) {
      try? FileManager.default.removeItem(at: folder.appending(path: path).deletingLastPathComponent())
    }
  }
}
