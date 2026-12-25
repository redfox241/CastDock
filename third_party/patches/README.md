# CastDock patches

All modifications to the vendored UxPlay tree live here as unified diffs and are
released under GPLv3 (see project `LICENSE`).

## 0001-castdock-bridge-output.patch

- Adds `-bridge-socket <path>` and the local `MDUX` bridge output server.
- Adds decoded PCM tap via GStreamer `tee` + `appsink`.
- Adds in-process state / client identity / video config / video frame / audio
  PCM / log forwarding.
- Apply to a fresh UxPlay 1.74 snapshot from the project root:

```bash
patch -p1 < third_party/patches/0001-castdock-bridge-output.patch
```

The vendored `third_party/UxPlay` directory already includes this patch so that
`scripts/build-uxplay.sh` can build the helper directly.
