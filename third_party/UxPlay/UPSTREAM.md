# UxPlay upstream source

- Project: UxPlay — An open-source AirPlay mirroring server
- Upstream: https://github.com/FDH2/UxPlay
- License: GNU GPL v3 (see `LICENSE`); parts under `lib/` are LGPL v2.1+ as noted in source headers.
- Snapshot: source tarball `refs/heads/master` (UxPlay 1.74) downloaded on 2026-12-24 for CastDock.
- This working tree contains CastDock's minimal bridge output patch. The same
  changes are stored as a GPLv3 patch in
  `third_party/patches/0001-castdock-bridge-output.patch` and include:
  - new `-bridge-socket <path>` option;
  - new `renderers/bridge_output.{c,h}`: Unix-domain bridge server speaking the
    `MDUX` protocol (hello, state, videoConfig/videoFrame with Annex-B
    keyframe/extradata scanning, audioConfig/audioPCM, clientIdentity, log);
  - `video_process` / `video_set_codec_and_size` forwarding of compressed
    H.264/HEVC access units and stream geometry;
  - `audio_renderer` tee/appsink tap for decoded PCM (S16LE, 44.1 kHz, stereo);
  - `report_client_request` forwarding client name / device ID;
  - line-buffered logs when bridge mode is enabled;
  - cleanup guard so SIGTERM during early startup cannot destroy partially
    initialized GStreamer renderers.
- The patch is released under GPLv3 together with CastDock.
