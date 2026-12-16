"""Zips a package folder for handing out: forward-slash paths, .sh files marked executable.

    python tools/zip_package.py <folder> <zip>

The folder itself becomes the top level inside the zip.
"""
import os
import sys
import zipfile

folder, target = os.path.abspath(sys.argv[1]), sys.argv[2]
top = os.path.basename(folder)
if os.path.exists(target):
    os.remove(target)
with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
    for root, _, names in os.walk(folder):
        for name in sorted(names):
            path = os.path.join(root, name)
            inside = top + "/" + os.path.relpath(path, folder).replace(os.sep, "/")
            info = zipfile.ZipInfo.from_file(path, inside)
            mode = 0o755 if name.endswith(".sh") or name.endswith(".exe") else 0o644
            info.external_attr = (0o100000 | mode) << 16  # regular file + permissions, for unzip on Linux
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(path, "rb") as source:
                archive.writestr(info, source.read())
print(f"{os.path.basename(target):<28} {os.path.getsize(target) // 1024:>8,} KB")
