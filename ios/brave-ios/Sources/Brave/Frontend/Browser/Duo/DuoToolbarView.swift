// Copyright (c) 2026 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Preferences
import UIKit

/// Brave Duo: Brave's toolbar buttons placed the iPhone Duo way, so the Duo's status column never
/// sits empty. The buttons float as glass capsules:
/// - in the status column under the clock (closed, and open as a book): back·forward, share,
///   new tab·tabs at the top, the menu at the bottom of the column;
/// - in the status strip beside the clock when the open Duo is rotated (no column).
///
/// It is just another `ToolbarProtocol` toolbar: `ToolbarHelper` wires every button to the same
/// `ToolbarDelegate` actions (and long-press menus) as Brave's own top and bottom toolbars.
@available(iOS 26.0, *)
final class DuoToolbarView: UIView, ToolbarProtocol {
  weak var tabToolbarDelegate: ToolbarDelegate?

  let tabsButton = TabsButton()
  let backButton = ToolbarButton()
  let forwardButton = ToolbarButton()
  let shareButton = ToolbarButton()
  let addTabButton = ToolbarButton()
  /// Required by `ToolbarProtocol`; the Duo toolbar always offers New Tab instead.
  let searchButton = ToolbarButton()
  let menuButton = ToolbarButton()
  var actionButtons: [UIButton] {
    [backButton, forwardButton, shareButton, addTabButton, tabsButton, menuButton]
  }

  /// Where the buttons go for the current window.
  enum Placement: Equatable {
    /// The Duo's status column along one edge; `top` is where the clock stack ends.
    case column(leading: Bool, width: CGFloat, top: CGFloat, bottom: CGFloat)
    /// The status strip across the top (open Duo rotated); `trailingReserve` keeps clear of
    /// the clock / Wi-Fi cluster at its trailing end.
    /// `centerY` is the clock row's centre, which the buttons line up with.
    case topStrip(height: CGFloat, centerY: CGFloat, trailingReserve: CGFloat)
    /// On the address bar's row at the bottom (open Duo held upright): back·forward before the
    /// address field, share, New Tab·Tabs and the menu after it — within thumb reach.
    /// `centerY` is the address field's centre.
    case bottomRow(centerY: CGFloat)
    case hidden
  }

  private enum UX {
    /// Safari's sizes: 46pt in the status column, 48pt in the top strip.
    static let buttonSize: CGFloat = 46
    static let stripButtonSize: CGFloat = 48
    /// Safari centres column buttons under the clock, which iOS draws ~6pt towards the content
    /// side of the column's centre.
    static let columnContentOffset: CGFloat = 6
    static let groupSpacing: CGFloat = 12
    static let edgeMargin: CGFloat = 16
  }

  /// Height of the address row that shares the top strip.
  static var stripRowHeight: CGFloat {
    TopToolbarView.UX.locationHeight + TopToolbarView.UX.locationPadding * 2
  }

  /// Trailing room a bottom row keeps (just the edge margin; no clock there).
  static var bottomRowTrailingReserve: CGFloat { UX.edgeMargin }

  /// Room the strip buttons take on each side, so the address row can sit between them.
  func stripInsets(trailingReserve: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
    let size = UX.stripButtonSize
    let leading = UX.edgeMargin + size * 2 + UX.groupSpacing
    let trailing = trailingReserve + size + UX.groupSpacing + size * 2 + UX.groupSpacing + size
      + UX.groupSpacing
    return (leading, trailing)
  }

  private let navGroup = DuoToolbarView.makeGlassGroup()
  private let shareGroup = DuoToolbarView.makeGlassGroup()
  private let tabsGroup = DuoToolbarView.makeGlassGroup()
  private let menuGroup = DuoToolbarView.makeGlassGroup()

  private var helper: ToolbarHelper?
  private let toolbarState: BrowserToolbarState
  private let privateBrowsingManager: PrivateBrowsingManager
  private(set) var placement: Placement = .hidden

  init(privateBrowsingManager: PrivateBrowsingManager, toolbarState: BrowserToolbarState) {
    self.privateBrowsingManager = privateBrowsingManager
    self.toolbarState = toolbarState
    super.init(frame: .zero)

    for group in [navGroup, shareGroup, tabsGroup, menuGroup] {
      addSubview(group)
    }
    navGroup.contentView.addSubview(backButton)
    navGroup.contentView.addSubview(forwardButton)
    shareGroup.contentView.addSubview(shareButton)
    tabsGroup.contentView.addSubview(addTabButton)
    tabsGroup.contentView.addSubview(tabsButton)
    menuGroup.contentView.addSubview(menuButton)
    searchButton.isHidden = true

    backButton.accessibilityIdentifier = "DuoToolbar.backButton"
    forwardButton.accessibilityIdentifier = "DuoToolbar.forwardButton"
    shareButton.accessibilityIdentifier = "DuoToolbar.shareButton"
    addTabButton.accessibilityIdentifier = "DuoToolbar.addTabButton"
    tabsButton.accessibilityIdentifier = "DuoToolbar.tabsButton"
    menuButton.accessibilityIdentifier = "DuoToolbar.menuButton"

    helper = ToolbarHelper(toolbar: self)
    updateButtonStyle()
    configureToolbarMenus(state: toolbarState)

    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
      self.updateButtonStyle()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  private func updateButtonStyle() {
    helper?.updateForTraitCollection(
      traitCollection,
      browserColors: privateBrowsingManager.browserColors,
      isBottomToolbar: true
    )
  }

  override func updateProperties() {
    super.updateProperties()
    backButton.isEnabled = toolbarState.canGoBack
    forwardButton.isEnabled = toolbarState.canGoForward
    shareButton.isEnabled = toolbarState.isPageSharable
    tabsButton.updateTabCount(toolbarState.tabCount)
  }

  /// Touches outside the glass groups go through to the page underneath.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let view = super.hitTest(point, with: event)
    return view === self ? nil : view
  }

  func apply(_ placement: Placement) {
    self.placement = placement
    isHidden = placement == .hidden
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    switch placement {
    case .hidden:
      break

    case .column(let leading, let width, let top, let bottom):
      // Vertical capsules, centred in the column. Short columns (closed landscape) get smaller
      // buttons and tighter gaps so the menu never runs into the groups above it.
      let available = bounds.height - top - bottom
      let needed = UX.buttonSize * 6 + UX.groupSpacing * 4
      let size = needed <= available ? UX.buttonSize : max(40, (available - 4 * 8) / 6)
      let gap: CGFloat = needed <= available ? UX.groupSpacing : 8
      let x = (leading ? 0 : bounds.width - width) + (width - size) / 2
        + (leading ? UX.columnContentOffset : -UX.columnContentOffset)
      var y = top
      layoutGroup(navGroup, buttons: [backButton, forwardButton], origin: .init(x: x, y: y), vertical: true, size: size)
      y = navGroup.frame.maxY + gap
      layoutGroup(shareGroup, buttons: [shareButton], origin: .init(x: x, y: y), vertical: true, size: size)
      y = shareGroup.frame.maxY + gap
      layoutGroup(tabsGroup, buttons: [addTabButton, tabsButton], origin: .init(x: x, y: y), vertical: true, size: size)
      // The menu sits with the other buttons (not alone at the bottom of the column).
      layoutGroup(
        menuGroup,
        buttons: [menuButton],
        origin: .init(x: x, y: tabsGroup.frame.maxY + gap),
        vertical: true,
        size: size
      )

    case .topStrip(_, let centerY, let trailingReserve):
      layoutRow(centerY: centerY, trailingReserve: trailingReserve)

    case .bottomRow(let centerY):
      layoutRow(centerY: centerY, trailingReserve: Self.bottomRowTrailingReserve)
    }
  }

  /// One horizontal row of capsules centred on `centerY`: back·forward on the leading side;
  /// share, New Tab·Tabs and the menu on the trailing side, before `trailingReserve`.
  private func layoutRow(centerY: CGFloat, trailingReserve: CGFloat) {
    let size = UX.stripButtonSize
    let y = centerY - size / 2
    layoutGroup(navGroup, buttons: [backButton, forwardButton], origin: .init(x: UX.edgeMargin, y: y), vertical: false, size: size)
    var x = bounds.width - trailingReserve - size
    layoutGroup(menuGroup, buttons: [menuButton], origin: .init(x: x, y: y), vertical: false, size: size)
    x -= UX.groupSpacing + size * 2
    layoutGroup(tabsGroup, buttons: [addTabButton, tabsButton], origin: .init(x: x, y: y), vertical: false, size: size)
    x -= UX.groupSpacing + size
    layoutGroup(shareGroup, buttons: [shareButton], origin: .init(x: x, y: y), vertical: false, size: size)
  }

  /// 1 = full toolbar, 0 = collapsed while scrolling (like Safari): every button fades out —
  /// unless `staysInColumn` (folded portrait, where the column is beside the page and would
  /// otherwise sit empty), then they all stay as they are.
  func setExpansion(_ expansion: CGFloat, staysInColumn: Bool) {
    let e = staysInColumn ? 1 : max(0, min(1, expansion))
    for group in [navGroup, shareGroup, tabsGroup, menuGroup] {
      group.alpha = e
      group.isUserInteractionEnabled = e > 0.5
      group.transform = e == 1 ? .identity : CGAffineTransform(scaleX: 0.7 + 0.3 * e, y: 0.7 + 0.3 * e)
    }
  }

  private func layoutGroup(
    _ group: UIVisualEffectView,
    buttons: [UIButton],
    origin: CGPoint,
    vertical: Bool,
    size: CGFloat = UX.buttonSize
  ) {
    let length = size * CGFloat(buttons.count)
    let transform = group.transform
    group.transform = .identity
    defer { group.transform = transform }
    group.frame = CGRect(
      origin: origin,
      size: vertical ? CGSize(width: size, height: length) : CGSize(width: length, height: size)
    )
    group.layer.cornerRadius = size / 2
    for (i, button) in buttons.enumerated() {
      let offset = size * CGFloat(i)
      button.frame = vertical
        ? CGRect(x: 0, y: offset, width: size, height: size)
        : CGRect(x: offset, y: 0, width: size, height: size)
    }
  }

  private static func makeGlassGroup() -> UIVisualEffectView {
    let glass = UIGlassEffect(style: .regular)
    glass.isInteractive = true
    let view = UIVisualEffectView(effect: glass)
    view.clipsToBounds = true
    view.layer.cornerCurve = .continuous
    return view
  }
}
