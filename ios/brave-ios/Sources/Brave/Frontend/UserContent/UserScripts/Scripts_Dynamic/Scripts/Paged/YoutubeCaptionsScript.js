// Copyright (c) 2026 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

// When a YouTube video enters native full screen, YouTube adds a <track> per
// caption language. WebKit then applies the system caption preference to
// them, showing or hiding tracks on its own, and YouTube adopts whatever is
// shown as the user's caption choice. That turns an explicit CC Off back on
// (and CC On off). Undo WebKit's automatic changes so the tracks follow the
// choice made in YouTube's player.
window.__firefox__.includeOnce("YoutubeCaptions", function($) {
  let modeDescriptor = Object.getOwnPropertyDescriptor(TextTrack.prototype, "mode");
  if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname) ||
      !modeDescriptor || !modeDescriptor.set) {
    return;
  }

  // The user's last caption choice in YouTube's player: true = off,
  // false = on, undefined = no choice made in this document.
  let explicitlyOff;

  let captionsEnabled = $(function(player) {
    if (!player || typeof player.getOption !== "function") {
      return undefined;
    }
    try {
      let track = player.getOption("captions", "track");
      return !!(track && track.languageCode);
    } catch (e) {
      return undefined;
    }
  });

  // Record caption state changes that follow a user tap (CC button or the
  // settings menu).
  document.addEventListener("click", $(function(event) {
    if (!event.isTrusted) {
      return;
    }
    let player = document.querySelector("#movie_player, .html5-video-player");
    let before = captionsEnabled(player);
    [300, 1000, 2500].forEach($(function(delay) {
      setTimeout($(function() {
        let after = captionsEnabled(player);
        if (after !== undefined && after !== before) {
          explicitlyOff = !after;
        }
      }), delay);
    }));
  }), true);

  // Tracks the page itself last set to "showing". Any other change of a
  // track's mode was made by WebKit.
  let shownByPage = new WeakSet();
  Object.defineProperty(TextTrack.prototype, "mode", {
    enumerable: modeDescriptor.enumerable,
    configurable: modeDescriptor.configurable,
    get: modeDescriptor.get,
    set: $(function(value) {
      if (value === "showing") {
        shownByPage.add(this);
      } else {
        shownByPage.delete(this);
      }
      modeDescriptor.set.call(this, value);
    })
  });

  let revertAutomaticChanges = $(function(video) {
    for (let i = 0; i < video.textTracks.length; i++) {
      let track = video.textTracks[i];
      if (track.kind !== "subtitles" && track.kind !== "captions") {
        continue;
      }
      let showing = track.mode === "showing";
      if (showing && !shownByPage.has(track) && explicitlyOff === true) {
        track.mode = "disabled";
      } else if (!showing && shownByPage.has(track)) {
        track.mode = "showing";
      }
    }
  });

  // Listen before YouTube does (it subscribes when it adds the tracks), so
  // the change is undone before YouTube's "change" handler reads it.
  let watchedVideos = new WeakSet();
  let watchVideo = $(function(event) {
    let video = event.target;
    if (!(video instanceof HTMLVideoElement) || watchedVideos.has(video)) {
      return;
    }
    watchedVideos.add(video);
    video.textTracks.addEventListener("change", $(function() {
      revertAutomaticChanges(video);
    }));
  });
  document.addEventListener("loadstart", watchVideo, true);
  document.addEventListener("play", watchVideo, true);
});
