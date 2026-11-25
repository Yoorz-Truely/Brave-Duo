// Copyright (c) 2026 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import BraveCore
import Foundation

/// Brave Duo: the app's own starting settings. Applied once, so anything changed later in
/// Settings stays as the user set it.
@MainActor enum DuoDefaults {
  private static let appliedKey = "duo.defaults.v1"

  static func applyOnce(searchEngines: SearchEngines, prefs: any PrefService) async {
    guard DuoDevice.isDuo, !UserDefaults.standard.bool(forKey: appliedKey) else { return }
    await searchEngines.waitForSearchEngines()

    // Google is the default search engine (Settings › Search Engines).
    if let google = searchEngines.orderedEngines.first(where: {
      $0.engineID?.caseInsensitiveCompare(InitialSearchEngines.SearchEngineID.google.rawValue)
        == .orderedSame
    }) {
      searchEngines.updateDefaultEngine(google.shortName, forType: .standard)
    }
    // Media keeps playing after leaving the app (Settings › Media › Background Audio).
    prefs.set(true, forPath: kMediaBackgroundingEnabled)

    UserDefaults.standard.set(true, forKey: appliedKey)
  }
}
