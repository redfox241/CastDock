#!/usr/bin/env python3
"""Assemble a minimal, relocatable GStreamer runtime inside the app bundle.

Copies the dependency closure of the UxPlay helper, its minimal plugin set and
the GStreamer plugin scanner from the locally extracted framework, preserves the
relative rpaths already present in GStreamer dylibs, and rewrites only the
helper's LC_RPATH to point at Contents/Resources/gstreamer/lib.
"""
import argparse
import os
import shutil
import subprocess
import sys

PLUGIN_NAMES = [
    "coreelements",
    "playback",
    "app",
    "audioconvert",
    "audioresample",
    "volume",
    "level",
    "autodetect",
    "libav",
    "videoparsersbad",
    "videoconvertscale",
    "typefindfunctions",
]
SYSTEM_PREFIXES = (
    "/usr/lib/",
    "/System/Library/",
    "/Library/Apple/",
    "/System/iOSSupport/",
)


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def deps_batch(paths):
    if not paths:
        return {}
    result = run(["/usr/bin/otool", "-L", *paths])
    if result.returncode != 0:
        raise RuntimeError(f"otool -L failed: {result.stderr[:500]}")
    deps = {}
    current = None
    for line in result.stdout.splitlines():
        if line and not line.startswith((" ", "\t")) and line.endswith(":"):
            current = line[:-1]
            deps.setdefault(current, [])
        elif current is not None and line.strip():
            dep = line.strip().split(" (compatibility version", 1)[0]
            if dep != current:
                deps.setdefault(current, []).append(dep)
    return deps


def rpaths_batch(paths):
    if not paths:
        return {}
    result = run(["/usr/bin/otool", "-l", *paths])
    if result.returncode != 0:
        raise RuntimeError(f"otool -l failed: {result.stderr[:500]}")
    rpaths = {}
    current = None
    expect_path = False
    for line in result.stdout.splitlines():
        if line and not line.startswith((" ", "\t")) and line.endswith(":"):
            current = line[:-1]
            rpaths.setdefault(current, [])
        elif "cmd LC_RPATH" in line:
            expect_path = True
        elif expect_path and line.strip().startswith("path "):
            value = line.strip().split("path ", 1)[1].split(" (offset", 1)[0]
            if current is not None:
                rpaths.setdefault(current, []).append(value)
            expect_path = False
        elif expect_path and line.strip() and not line.strip().startswith("cmdsize"):
            expect_path = False
    return rpaths


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--framework", required=True, help="GStreamer.framework/Versions/1.0 root")
    parser.add_argument("--helper", required=True, help="Helper binary inside the app bundle")
    parser.add_argument("--output", required=True, help="Runtime root (Contents/Resources/gstreamer)")
    parser.add_argument("--plugins", default=",".join(PLUGIN_NAMES))
    args = parser.parse_args()

    framework = os.path.abspath(args.framework)
    libdir = os.path.join(framework, "lib")
    plugin_dir = os.path.join(libdir, "gstreamer-1.0")
    scanner_src = os.path.join(framework, "libexec", "gstreamer-1.0", "gst-plugin-scanner")
    helper = os.path.abspath(args.helper)
    output = os.path.abspath(args.output)
    out_lib = os.path.join(output, "lib")
    out_plugins = os.path.join(out_lib, "gstreamer-1.0")
    out_scanner_dir = os.path.join(output, "libexec", "gstreamer-1.0")
    out_scanner = os.path.join(out_scanner_dir, "gst-plugin-scanner")

    plugin_names = [name.strip() for name in args.plugins.split(",") if name.strip()]
    plugin_sources = [os.path.join(plugin_dir, f"libgst{name}.dylib") for name in plugin_names]
    missing_plugins = [path for path in plugin_sources if not os.path.exists(path)]
    if missing_plugins:
        raise SystemExit(f"Missing GStreamer plugins: {missing_plugins}")
    if not os.path.exists(scanner_src):
        raise SystemExit(f"Missing GStreamer plugin scanner: {scanner_src}")
    if not os.path.isdir(libdir):
        raise SystemExit(f"Missing GStreamer lib directory: {libdir}")
    if not os.path.exists(helper):
        raise SystemExit(f"Missing helper: {helper}")

    seeds = [helper, scanner_src, *plugin_sources]
    needed = set(seeds)
    frontier = list(seeds)
    rewrites = []  # (source_file, old_dep, new_dep)
    unresolved_rpath = []
    external_abs = set()

    while frontier:
        batch = frontier
        frontier = []
        deps_map = deps_batch(batch)
        for path in batch:
            for dep in deps_map.get(path, []):
                if dep.startswith("@rpath/"):
                    name = dep[len("@rpath/"):]
                    if name == os.path.basename(path):
                        continue
                    candidate = os.path.join(libdir, name)
                    if os.path.exists(candidate):
                        if candidate not in needed:
                            needed.add(candidate)
                            frontier.append(candidate)
                    else:
                        unresolved_rpath.append((path, dep))
                elif dep.startswith(("@loader_path", "@executable_path")):
                    continue
                elif dep.startswith(SYSTEM_PREFIXES):
                    continue
                else:
                    base = os.path.basename(dep)
                    candidate = os.path.join(libdir, base)
                    if ("/GStreamer.framework/" in dep or dep.startswith(framework)) and os.path.exists(candidate):
                        rewrites.append((path, dep, f"@rpath/{base}"))
                        if candidate not in needed:
                            needed.add(candidate)
                            frontier.append(candidate)
                    else:
                        external_abs.add((path, dep))

    if unresolved_rpath:
        raise SystemExit(f"Unresolved @rpath dependencies: {unresolved_rpath[:5]}")
    if external_abs:
        raise SystemExit(f"Unexpected external dependencies: {sorted(external_abs)[:8]}")

    if os.path.exists(output):
        shutil.rmtree(output)
    os.makedirs(out_lib, exist_ok=True)
    os.makedirs(out_plugins, exist_ok=True)
    os.makedirs(out_scanner_dir, exist_ok=True)

    source_to_output = {helper: helper, scanner_src: out_scanner}
    copied_lib_count = 0
    for src in sorted(needed):
        if src in (helper, scanner_src) or src in plugin_sources:
            continue
        if not src.startswith(libdir + os.sep) or os.path.dirname(src) != libdir:
            raise SystemExit(f"Unexpected library location: {src}")
        dst = os.path.join(out_lib, os.path.basename(src))
        shutil.copy2(src, dst)
        os.chmod(dst, 0o755)
        source_to_output[src] = dst
        copied_lib_count += 1
    for src in plugin_sources:
        dst = os.path.join(out_plugins, os.path.basename(src))
        shutil.copy2(src, dst)
        os.chmod(dst, 0o755)
        source_to_output[src] = dst
    shutil.copy2(scanner_src, out_scanner)
    os.chmod(out_scanner, 0o755)

    # Rewrite any absolute framework dependencies to @rpath before fixing rpaths.
    for src_file, old_dep, new_dep in rewrites:
        dst = source_to_output.get(src_file)
        if not dst:
            continue
        result = run(["/usr/bin/install_name_tool", "-change", old_dep, new_dep, dst])
        if result.returncode != 0:
            raise RuntimeError(f"install_name_tool -change failed on {dst}: {result.stderr[:500]}")

    target_helper_rpath = "@loader_path/../Resources/gstreamer/lib"
    all_outputs = [helper] + sorted(p for p in source_to_output.values() if p != helper)
    rpaths = rpaths_batch(all_outputs)
    for path in all_outputs:
        current_rpaths = rpaths.get(path, [])
        if path == helper:
            desired = target_helper_rpath
        else:
            if path == out_scanner:
                rel = os.path.relpath(out_lib, os.path.dirname(path))
            elif path.startswith(out_plugins + os.sep):
                rel = os.path.relpath(out_lib, os.path.dirname(path))
            else:
                rel = os.path.relpath(out_lib, os.path.dirname(path))
            desired = "@loader_path" if rel == "." else "@loader_path/" + rel
        for rpath in current_rpaths:
            if not rpath.startswith("@"):
                result = run(["/usr/bin/install_name_tool", "-delete_rpath", rpath, path])
                if result.returncode != 0:
                    raise RuntimeError(f"delete_rpath failed on {path}: {result.stderr[:500]}")
        if desired not in current_rpaths and not (path == helper and target_helper_rpath in current_rpaths):
            result = run(["/usr/bin/install_name_tool", "-add_rpath", desired, path])
            if result.returncode != 0:
                raise RuntimeError(f"add_rpath failed on {path}: {result.stderr[:500]}")

    # Final verification of the packaged closure.
    verify_outputs = [helper, out_scanner, *sorted(
        os.path.join(out_lib, f) for f in os.listdir(out_lib) if f.endswith(".dylib")
    ), *sorted(
        os.path.join(out_plugins, f) for f in os.listdir(out_plugins) if f.endswith(".dylib")
    )]
    verify_deps = deps_batch(verify_outputs)
    verify_rpaths = rpaths_batch(verify_outputs)
    available_libs = {f for f in os.listdir(out_lib) if f.endswith(".dylib")}
    problems = []
    for path, deps in verify_deps.items():
        for dep in deps:
            if dep.startswith("@rpath/"):
                if os.path.basename(dep) == os.path.basename(path):
                    continue
                if os.path.basename(dep) not in available_libs:
                    problems.append((os.path.basename(path), dep))
            elif dep.startswith(SYSTEM_PREFIXES):
                continue
            elif dep.startswith(("@loader_path", "@executable_path")):
                continue
            else:
                problems.append((os.path.basename(path), dep))
    for path, values in verify_rpaths.items():
        for value in values:
            if not value.startswith("@"):
                problems.append((os.path.basename(path), f"absolute rpath {value}"))
        if path == helper and target_helper_rpath not in values:
            problems.append(("uxplay", f"helper missing {target_helper_rpath}"))
    if problems:
        raise SystemExit(f"Packaged runtime verification failed: {problems[:10]}")

    total = sum(
        os.path.getsize(os.path.join(root, filename))
        for root, _, files in os.walk(output)
        for filename in files
    )
    print(f"Packaged GStreamer runtime: {copied_lib_count} libraries, {len(plugin_sources)} plugins, "
          f"{total / (1024 * 1024):.1f} MiB -> {output}")


if __name__ == "__main__":
    main()
