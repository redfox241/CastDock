# Third-Party Notices

CastDock is distributed under the **GNU General Public License v3.0** (see `LICENSE`).

## UxPlay

- Project: UxPlay — AirPlay Unix mirroring server
- Upstream: https://github.com/FDH2/UxPlay
- License: GNU GPL v3 (or later); parts of `lib/` are LGPL v2.1 or later as noted in source headers.
- Copyright: the UxPlay contributors.
- Vendored source: `third_party/UxPlay/` (UxPlay 1.74 snapshot with the CastDock bridge patch applied; see `third_party/UxPlay/UPSTREAM.md`).
- Modifications: `third_party/patches/0001-castdock-bridge-output.patch`, released under GPLv3.

## GStreamer

UxPlay uses GStreamer and its plugins at runtime. CastDock bundles a minimal self-contained GStreamer **1.28.10** runtime assembled from the official GStreamer macOS universal packages:

- Runtime libraries/plugins: `Contents/Resources/gstreamer/`
- Upstream version manifest and collected third-party license texts:
  `Contents/Resources/Licenses/GStreamer/` (`VERSIONS.txt`, `README-LICENSE-INFO.txt`, license files)
- Source availability and written offer information:
  `Contents/Resources/OpenSource/GStreamer-SOURCES.md`
- Complete CastDock + UxPlay corresponding source archive:
  `Contents/Resources/OpenSource/CastDock-<version>-source.tar.gz`
- Companion third-party source archive (GStreamer modules, FFmpeg 7.1, GLib,
  PCRE2, ORC, zlib, bzip2, libffi-meson 3.2.9999.5, proxy-libintl 0.5 + Cerbero patch):
  `dist/CastDock-<version>-third-party-sources.tar.gz`
  (manifest/checksums: `Contents/Resources/OpenSource/ThirdParty-Sources-Manifest.md`)

GStreamer core and most bundled plugins are LGPL; FFmpeg libraries are LGPL 2.1+; additional dependency licenses are included in `Licenses/GStreamer/`.

## Apple frameworks

CastDock links only against Apple system frameworks (SwiftUI, AppKit, AVFoundation, CoreMediaIO, Metal/MetalKit, VideoToolbox, CoreBluetooth, Network, CryptoKit). No Apple private frameworks or Apple binary code are bundled. Apple, AirPlay, iPhone and related names are trademarks of Apple Inc.; this project is not affiliated with Apple.
