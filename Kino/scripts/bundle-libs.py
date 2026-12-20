#!/usr/bin/env python3
"""Copies the Homebrew libraries an app links to into its Frameworks folder and
points the app at the copies, so it keeps working when Homebrew upgrades them.

Usage: bundle-libs.py App.app          copy and relink
       bundle-libs.py --list lib...    print the libraries that would be copied
"""
import os, re, shutil, subprocess, sys

def links(path):
    out = subprocess.run(["otool", "-L", path], check=True, capture_output=True, text=True).stdout
    return re.findall(r"^\s+(\S+) \(compat", out, re.M)

def resolve(name, owner):
    if name.startswith(("/usr/lib/", "/System/")):
        return None
    if name.startswith("/"):
        return os.path.realpath(name)
    base = os.path.basename(name)
    for folder in (os.path.dirname(owner), "/opt/homebrew/lib"):
        if os.path.exists(os.path.join(folder, base)):
            return os.path.realpath(os.path.join(folder, base))
    if name.startswith("@executable_path") or name.startswith("@rpath/lib") is False:
        return None
    sys.exit(f"error: {owner} needs {name}, which was not found")

def closure(roots):
    found, queue = {}, list(roots)
    while queue:
        owner = queue.pop()
        for name in links(owner):
            real = resolve(name, owner)
            if real and real != os.path.realpath(owner) and real not in found:
                found[real] = os.path.basename(real)
                queue.append(real)
    return found

def relink(target, original, found):
    args = []
    for name in links(target):
        real = resolve(name, original)
        if real in found:
            args += ["-change", name, "@rpath/" + found[real]]
    if target.endswith(".dylib"):
        args += ["-id", "@rpath/" + os.path.basename(target)]
    if args:
        subprocess.run(["install_name_tool", *args, target], check=True, stderr=subprocess.DEVNULL)

if sys.argv[1] == "--list":
    libs = closure(sys.argv[2:])
    for path in sorted(libs, key=os.path.getsize, reverse=True):
        print(f"{os.path.getsize(path) / 1e6:7.1f} MB  {libs[path]}")
    print(f"{sum(map(os.path.getsize, libs)) / 1e6:7.1f} MB  total")
    sys.exit()

app = sys.argv[1].rstrip("/")
macos = os.path.join(app, "Contents/MacOS")
binaries = [os.path.join(macos, f) for f in os.listdir(macos)]
frameworks = os.path.join(app, "Contents/Frameworks")
os.makedirs(frameworks, exist_ok=True)
libs = closure(binaries)
for real, base in libs.items():
    copy = os.path.join(frameworks, base)
    shutil.copy(real, copy)
    os.chmod(copy, 0o755)
    relink(copy, real, libs)
for binary in binaries:
    relink(binary, binary, libs)
print(f"Bundled {len(libs)} libraries")
