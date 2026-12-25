# GStreamer Source Availability

CastDock bundles a minimal GStreamer runtime assembled from the official
GStreamer **1.28.10** macOS universal packages (cerbero), used by the patched
UxPlay helper for AirPlay protocol handling and media decoding.

## Included in this app

- GStreamer runtime libraries and plugins: `Contents/Resources/gstreamer/`
- Complete third-party license texts collected by the GStreamer packages:
  `Contents/Resources/Licenses/GStreamer/`
- Exact component versions: `Contents/Resources/Licenses/GStreamer/VERSIONS.txt`
- CastDock + UxPlay corresponding source archive:
  `Contents/Resources/OpenSource/CastDock-<version>-source.tar.gz`
  (contains `LICENSE`, `THIRD_PARTY_NOTICES.md`, the patched UxPlay 1.74 source and
  all CastDock source, tests, scripts and patches)
- Third-party source archive distributed alongside the DMG:
  `dist/CastDock-<version>-third-party-sources.tar.gz`
  (GStreamer 1.28.10 core + base/good/bad/ugly/libav modules, FFmpeg 7.1,
  GLib 2.82.4, PCRE2 10.42, ORC 0.4.42, zlib 1.3.1, bzip2 1.0.8,
  libffi-meson-3.2.9999.5, proxy-libintl 0.5 + Cerbero patch;
  checksums are in `Contents/Resources/OpenSource/ThirdParty-Sources-Manifest.md`)

## Corresponding GStreamer and dependency sources

The bundled libraries are LGPL/GPL/BSD/MIT components. Their corresponding
source code is available from the upstream projects at the versions recorded in
`VERSIONS.txt`, including:

- GStreamer core and plugins 1.28.10:
  https://gstreamer.freedesktop.org/src/ (for example
  `https://gstreamer.freedesktop.org/src/gstreamer/gstreamer-1.28.10.tar.xz`,
  `gst-plugins-base`, `gst-plugins-good`, `gst-plugins-bad`,
  `gst-plugins-ugly`, `gst-libav`)
- FFmpeg 7.1 (libavcodec/libavformat/libavfilter/libavutil/libswscale/libswresample):
  https://ffmpeg.org/releases/ffmpeg-7.1.tar.xz
- GLib/GObject 2.82.4:
  https://download.gnome.org/sources/glib/2.82/glib-2.82.4.tar.xz
- libffi Meson port 3.2.9999.5 (exact GStreamer Cerbero version):
  https://origin.gstreamer.freedesktop.org/data/src/mirror/libffi/libffi-meson-3.2.9999.5.tar.bz2
- proxy-libintl 0.5: https://github.com/frida/proxy-libintl/archive/refs/tags/0.5.tar.gz
  plus GStreamer Cerbero patch `0001-Rename-symbols-for-compatibility-with-gettext.patch`
- Additional dependency versions and licenses are listed in
  `VERSIONS.txt` and under `Licenses/GStreamer/`; upstream release archives are
  available from each project's official source distribution.

For convenience, the GStreamer packages used to build this runtime are the
official universal packages under
`https://gstreamer.freedesktop.org/data/pkg/osx/1.28.10/` (runtime and devel),
and the exact component version manifest is copied from their `versions.txt`.
