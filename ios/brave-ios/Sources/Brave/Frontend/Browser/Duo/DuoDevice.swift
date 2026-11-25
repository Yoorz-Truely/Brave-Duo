// Copyright (c) 2026 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import UIKit

/// Brave Duo: helpers for iPhone Duo specific layout decisions.
///
/// Kept in its own folder so upstream Brave merges stay simple.
enum DuoDevice {
  /// Hardware model identifiers of foldable iPhone Duo devices.
  private static let duoModelIdentifiers: Set<String> = ["iPhone19,4"]

  /// Whether the app is running on an iPhone Duo (device or simulator).
  static let isDuo: Bool = {
    if let simulatorModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
      return duoModelIdentifiers.contains(simulatorModel)
    }
    var systemInfo = utsname()
    uname(&systemInfo)
    let machine = withUnsafeBytes(of: &systemInfo.machine) { buffer in
      String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return duoModelIdentifiers.contains(machine)
  }()

  /// Whether `view` is currently shown on the Duo's large inner (unfolded) display.
  ///
  /// The outer display is 466x678 points and the inner one 669x951, so the longest screen edge
  /// tells them apart regardless of rotation or how much of the screen the window uses.
  @MainActor
  static func isOnInnerDisplay(_ view: UIView) -> Bool {
    guard isDuo, let screen = view.window?.windowScene?.screen else { return false }
    return max(screen.bounds.width, screen.bounds.height) > 800
  }

  /// Brave Duo puts the address bar at the bottom in portrait-shaped windows and at the top in
  /// landscape-shaped ones, in every fold state.
  static func prefersBottomBar(windowSize size: CGSize) -> Bool {
    size.height > size.width
  }

  /// Like Safari: when the Duo is open in a landscape-shaped window (book / half-open book), turn
  /// the status column off so the clock sits in a single top bar with the controls, and the page
  /// gets the full width.
  @MainActor
  static func prefersHorizontalBars(_ view: UIView, windowSize: CGSize? = nil) -> Bool {
    let size = windowSize ?? view.bounds.size
    return isOnInnerDisplay(view) && size.width > size.height
  }

  /// How far down the status column the clock / Wi-Fi / battery stack reaches.
  @MainActor
  static func statusStackHeight(_ view: UIView) -> CGFloat {
    // Closed landscape hides the status bar; only the front camera sits at the top of the column.
    if view.window?.windowScene?.statusBarManager?.isStatusBarHidden == true { return 84 }
    // Below the clock's own glass capsule, with Safari's ~12pt gap.
    // Measured from Safari: buttons start ~24pt below the clock cluster.
    return isOnInnerDisplay(view) ? 118 : 174
  }

  /// Where the Duo toolbar buttons go for `view`'s current window: the status column when there
  /// is one (closed, open book), the status strip across the top when the open Duo is rotated.
  @available(iOS 26.0, *)
  @MainActor
  static func toolbarPlacement(for view: UIView) -> DuoToolbarView.Placement {
    guard isDuo else { return .hidden }
    let insets = view.safeAreaInsets
    let bottom = max(insets.bottom, 12)
    let statusBarHidden = view.window?.windowScene?.statusBarManager?.isStatusBarHidden == true
    if insets.right >= 20, insets.right >= insets.left {
      if statusBarHidden {
        // Closed landscape, column on the right ("hinge up"): the camera is at the bottom of the
        // column, so start near the top and keep the bottom clear (as Safari does).
        return .column(leading: false, width: insets.right, top: 24, bottom: 96)
      }
      return .column(leading: false, width: insets.right, top: statusStackHeight(view), bottom: bottom)
    }
    if insets.left >= 20 {
      // Closed landscape, column on the left ("hinge down"): the camera is at the top.
      return .column(leading: true, width: insets.left, top: statusStackHeight(view), bottom: bottom)
    }
    if insets.top >= 20 {
      // Line the buttons up with the clock row and keep clear of the clock cluster.
      // The clock row sits a little below the middle of the top inset (measured: 47pt of 82pt).
      let statusFrame = view.window?.windowScene?.statusBarManager?.statusBarFrame ?? .zero
      let centerY = statusFrame.height >= 20 ? statusFrame.midY : insets.top / 2 + 6
      return .topStrip(height: insets.top, centerY: centerY, trailingReserve: 156)
    }
    return .hidden
  }
}
