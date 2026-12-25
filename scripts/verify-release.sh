#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
APP="/Applications/CastDock.app"

if [[ ! -d "$APP" ]]; then
    echo "Error: installed app not found at $APP (run ./scripts/build-app.sh)" >&2
    exit 1
fi

/usr/bin/python3 - "$PROJECT_ROOT" "$VERSION" "$APP" <<'PY'
import glob
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time

project, version, app = sys.argv[1], sys.argv[2], sys.argv[3]
dist = os.path.join(project, "dist")
dmg = os.path.join(dist, f"CastDock-{version}.dmg")
source_archive = os.path.join(dist, f"CastDock-{version}-source.tar.gz")
third_party_archive = os.path.join(dist, f"CastDock-{version}-third-party-sources.tar.gz")
runtime = os.path.join(app, "Contents", "Resources", "gstreamer")
helper = os.path.join(app, "Contents", "Helpers", "uxplay")


def fail(message):
    raise AssertionError(message)


def run_check(cmd, **kwargs):
    result = subprocess.run(cmd, capture_output=True, text=True, **kwargs)
    if result.returncode != 0:
        fail(f"command failed ({result.returncode}): {' '.join(cmd)}\n{result.stderr}")
    return result


def cleanup_process(proc):
    if proc is None or proc.poll() is not None:
        return
    try:
        proc.terminate()
        proc.wait(timeout=3)
    except Exception:
        try:
            proc.kill()
            proc.wait(timeout=3)
        except Exception:
            pass


# 1. Code signatures and artifacts.
for target in [app, helper]:
    run_check(["codesign", "--verify", "--deep", "--strict", target])
for artifact in [dmg, source_archive, third_party_archive]:
    if not os.path.exists(artifact):
        fail(f"missing artifact: {artifact}")
run_check(["codesign", "--verify", dmg])
run_check(["hdiutil", "verify", dmg])

# 2. Installed app launch smoke without development GStreamer overrides.
env = {k: v for k, v in os.environ.items() if not k.startswith(("GST_", "CASTDOCK_"))}
app_proc = subprocess.Popen(
    [os.path.join(app, "Contents", "MacOS", "CastDock")],
    env=env,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
)
try:
    time.sleep(3)
    if app_proc.poll() is not None:
        fail(f"installed app exited early with status {app_proc.returncode}")
finally:
    cleanup_process(app_proc)

# 3. Installed helper bridge smoke using only bundled runtime paths.
helper_env = {
    "PATH": "/usr/bin:/bin",
    "HOME": os.environ.get("HOME", "/tmp"),
    "GST_PLUGIN_PATH": os.path.join(runtime, "lib", "gstreamer-1.0"),
    "GST_PLUGIN_PATH_1_0": os.path.join(runtime, "lib", "gstreamer-1.0"),
    "GST_PLUGIN_SYSTEM_PATH": os.path.join(runtime, "lib", "gstreamer-1.0"),
    "GST_PLUGIN_SYSTEM_PATH_1_0": os.path.join(runtime, "lib", "gstreamer-1.0"),
    "GST_PLUGIN_SCANNER": os.path.join(runtime, "libexec", "gstreamer-1.0", "gst-plugin-scanner"),
    "GST_PLUGIN_SCANNER_1_0": os.path.join(runtime, "libexec", "gstreamer-1.0", "gst-plugin-scanner"),
    "GST_REGISTRY": "/tmp/castdock-verify-release-registry.bin",
}
sock_path = "/tmp/castdock-verify-release.sock"
for stale in [helper_env["GST_REGISTRY"], sock_path]:
    try:
        os.unlink(stale)
    except FileNotFoundError:
        pass
helper_proc = subprocess.Popen(
    [
        helper,
        "-n", "CastDock 1",
        "-nh",
        "-m", "02:4D:44:55:58:01",
        "-p", "8200",
        "-s", "1920x1080@60",
        "-vs", "fakesink",
        "-as", "fakesink",
        "-bridge-socket", sock_path,
    ],
    env=helper_env,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
)
try:
    client = None
    for _ in range(150):
        if helper_proc.poll() is not None:
            break
        try:
            c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            c.settimeout(2)
            c.connect(sock_path)
            client = c
            break
        except (FileNotFoundError, ConnectionRefusedError, OSError):
            time.sleep(0.1)
    if client is None:
        fail("installed helper did not open bridge socket")
    types = []
    try:
        for _ in range(2):
            header = b""
            while len(header) < 24:
                chunk = client.recv(24 - len(header))
                if not chunk:
                    raise EOFError("bridge closed during header")
                header += chunk
            magic, ver, msg_type, flags, reserved, seq, length = struct.unpack(">IHHHHQI", header)
            if magic != 0x4D445558 or ver != 1:
                fail(f"bad bridge header magic={magic:#x} version={ver}")
            payload = b""
            while len(payload) < length:
                chunk = client.recv(length - len(payload))
                if not chunk:
                    raise EOFError("bridge closed during payload")
                payload += chunk
            types.append(msg_type)
    finally:
        client.close()
    if types != [1, 2]:
        fail(f"unexpected bridge message types: {types}")
    time.sleep(1.0)
    if helper_proc.poll() is not None:
        fail(f"installed helper exited early with status {helper_proc.returncode}")
    helper_proc.send_signal(signal.SIGTERM)
    output, _ = helper_proc.communicate(timeout=5)
    if helper_proc.returncode != 0:
        fail(f"installed helper failed to stop cleanly: {helper_proc.returncode}")
    if os.path.exists(sock_path):
        fail("bridge socket was not cleaned up")
    for marker in [
        "Initialized server socket(s)",
        "using network ports UDP 8200 8201 8202",
        "using user-set MAC address 02:4D:44:55:58:01",
        "Stopping RAOP Server",
    ]:
        if marker not in output:
            fail(f"missing helper log marker: {marker}")
finally:
    cleanup_process(helper_proc)

# 4. Relocatable dependency/rpath audit.
files = [helper, os.path.join(runtime, "libexec", "gstreamer-1.0", "gst-plugin-scanner")]
files += glob.glob(os.path.join(runtime, "lib", "*.dylib"))
files += glob.glob(os.path.join(runtime, "lib", "gstreamer-1.0", "*.dylib"))
for path in files:
    deps = run_check(["otool", "-L", path]).stdout
    for line in deps.splitlines():
        stripped = line.strip()
        if stripped.startswith(("/Users/", "/Library/Frameworks/GStreamer", "/usr/local/Cellar")):
            fail(f"absolute dependency in {os.path.basename(path)}: {stripped}")
    load = run_check(["otool", "-l", path]).stdout
    expect_rpath = False
    for line in load.splitlines():
        if "cmd LC_RPATH" in line:
            expect_rpath = True
        elif expect_rpath and line.strip().startswith("path "):
            value = line.strip().split("path ", 1)[1].split(" (offset", 1)[0]
            if not value.startswith("@"):
                fail(f"absolute rpath in {os.path.basename(path)}: {value}")
            expect_rpath = False
if f"@loader_path/../Resources/gstreamer/lib" not in run_check(["otool", "-l", helper]).stdout:
    fail("helper missing bundled runtime rpath")

# 5. Licenses/source archive contents and app icon.
resources = os.path.join(app, "Contents", "Resources")
for relative in [
    "LICENSE",
    "THIRD_PARTY_NOTICES.md",
    "AppIcon.icns",
    "Licenses/GStreamer/VERSIONS.txt",
    "OpenSource/GStreamer-SOURCES.md",
    "OpenSource/ThirdParty-Sources-Manifest.md",
]:
    if not os.path.exists(os.path.join(resources, relative)):
        fail(f"missing bundled resource: {relative}")
import plistlib
with open(os.path.join(app, "Contents", "Info.plist"), "rb") as plist_handle:
    installed_plist = plistlib.load(plist_handle)
if installed_plist.get("CFBundleIconFile") != "AppIcon":
    fail(f"unexpected CFBundleIconFile: {installed_plist.get('CFBundleIconFile')!r}")
icon_check = run_check(["sips", "-g", "pixelWidth", "-g", "pixelHeight", os.path.join(resources, "AppIcon.icns")])
if "1024" not in icon_check.stdout:
    fail(f"app icon does not contain a 1024px representation: {icon_check.stdout}")

names = run_check(["tar", "-tzf", source_archive]).stdout
for required in [
    "LICENSE",
    "third_party/UxPlay/uxplay.cpp",
    "third_party/patches/0001-castdock-bridge-output.patch",
    "Sources/CastDockCore/BLEHIDPeripheral.swift",
    "Sources/CastDock/Resources/AppIcon.icns",
    "design/icon/AppIcon-source.webp",
    "scripts/build-app-icon.sh",
    "scripts/build-app.sh",
]:
    if required not in names:
        fail(f"missing source archive entry: {required}")

manifest = run_check(["tar", "-xOzf", third_party_archive, "SOURCES.md"]).stdout
for required in [
    "gstreamer-1.28.10.tar.xz",
    "ffmpeg-7.1.tar.xz",
    "glib-2.82.4.tar.gz",
    "libffi-meson-3.2.9999.5.tar.bz2",
    "proxy-libintl-0.5.tar.gz",
    "proxy-libintl-0.5-cerbero.patch",
]:
    if required not in manifest:
        fail(f"missing third-party manifest entry: {required}")
third_party_entries = run_check(["tar", "-tzf", third_party_archive]).stdout.splitlines()
if len(third_party_entries) < 15:
    fail(f"third-party archive unexpectedly small: {len(third_party_entries)} entries")

# 6. DMG mount and embedded app verification.
mount_point = "/tmp/castdock-verify-release-dmg"
shutil.rmtree(mount_point, ignore_errors=True)
os.makedirs(mount_point, exist_ok=True)
run_check(["hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mount_point, dmg])
try:
    mounted_app = os.path.join(mount_point, "CastDock.app")
    if not os.path.isdir(mounted_app):
        fail("app missing inside DMG")
    if not os.path.islink(os.path.join(mount_point, "Applications")):
        fail("Applications symlink missing in DMG")
    run_check(["codesign", "--verify", "--deep", "--strict", mounted_app])
    if not os.path.exists(os.path.join(mounted_app, "Contents", "Resources", "OpenSource", "ThirdParty-Sources-Manifest.md")):
        fail("manifest missing in DMG app")
    if not os.path.exists(os.path.join(mounted_app, "Contents", "Resources", "AppIcon.icns")):
        fail("app icon missing in DMG app")
finally:
    subprocess.run(["hdiutil", "detach", mount_point], capture_output=True, text=True)

print(f"Release verification PASSED: {app}")
print(f"  runtime files audited: {len(files)}")
print(f"  DMG: {dmg}")
print(f"  source archive: {source_archive}")
print(f"  third-party sources: {third_party_archive} ({len(third_party_entries)} entries)")
PY
