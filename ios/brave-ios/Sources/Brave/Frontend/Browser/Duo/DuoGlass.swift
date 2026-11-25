// Copyright (c) 2026 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import UIKit

/// Brave Duo: the chrome has no solid bars — the address field, the Shields/Rewards group and the
/// tab strip are separate glass pieces floating over the page (Safari's design language).
enum DuoGlass {
  /// Shared corner radius of the address field, Shields/Rewards group and tab strip.
  static let cornerRadius: CGFloat = 16

  /// A glass background view to place behind a piece of chrome.
  static func makeBackground(cornerRadius: CGFloat = cornerRadius, interactive: Bool = true) -> UIView {
    if #available(iOS 26.0, *) {
      let glass = UIGlassEffect(style: .regular)
      glass.isInteractive = interactive
      let view = UIVisualEffectView(effect: glass)
      view.clipsToBounds = true
      view.layer.cornerRadius = cornerRadius
      view.layer.cornerCurve = .continuous
      view.isUserInteractionEnabled = false
      return view
    }
    let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    view.clipsToBounds = true
    view.layer.cornerRadius = cornerRadius
    view.layer.cornerCurve = .continuous
    view.isUserInteractionEnabled = false
    return view
  }

  /// Puts a glass background behind `content` (a subview of `container`), inset by `padding`.
  @discardableResult
  static func addBackground(
    behind content: UIView,
    in container: UIView,
    padding: UIEdgeInsets = .zero,
    cornerRadius: CGFloat = cornerRadius
  ) -> UIView {
    let background = makeBackground(cornerRadius: cornerRadius)
    container.insertSubview(background, belowSubview: content)
    background.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      background.topAnchor.constraint(equalTo: content.topAnchor, constant: -padding.top),
      background.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: padding.bottom),
      background.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: -padding.left),
      background.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: padding.right),
    ])
    return background
  }
}
