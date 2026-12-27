#!/usr/bin/env python3
"""Apply Android SELinux file_contexts onto a loop-mounted ext4 partition tree."""

import os
import re
import stat
import sys

MODE_MAP = {
    "--": stat.S_IFREG,
    "-d": stat.S_IFDIR,
    "-l": stat.S_IFLNK,
    "-c": stat.S_IFCHR,
    "-b": stat.S_IFBLK,
    "-s": stat.S_IFSOCK,
    "-p": stat.S_IFIFO,
}


def load_contexts(paths):
    rules = []
    for path in paths:
        if not path or not os.path.isfile(path):
            continue
        with open(path, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#"):
                    continue
                parts = line.split()
                if len(parts) == 2:
                    pattern, ctx = parts
                    ftype = None
                elif len(parts) >= 3 and parts[1] in MODE_MAP:
                    pattern, ftype, ctx = parts[0], MODE_MAP[parts[1]], parts[2]
                else:
                    continue
                try:
                    regex = re.compile(f"^(?:{pattern})$")
                    rules.append((regex, ftype, ctx))
                except re.error:
                    continue
    return rules


def find_context(rules, vpath, st_mode, default_ctx):
    ifmt = stat.S_IFMT(st_mode)
    # Last matching rule wins in Android file_contexts
    for regex, ftype, ctx in reversed(rules):
        if ftype is not None and ftype != ifmt:
            continue
        if regex.match(vpath):
            return ctx
    return default_ctx


def main():
    if len(sys.argv) < 4:
        print(f"Usage: {sys.argv[0]} <mount_root> <mount_prefix> <file_contexts> [<file_contexts>...]")
        sys.exit(1)

    mount_root = os.path.abspath(sys.argv[1])
    mount_prefix = sys.argv[2].rstrip("/")
    rules = load_contexts(sys.argv[3:])
    if not rules:
        print("WARNING: No file_contexts rules loaded.")
        sys.exit(0)

    default_ctx = "u:object_r:system_file:s0"
    labeled = 0
    errors = 0

    def label_one(full_path, rel_path):
        nonlocal labeled, errors
        vpath = f"{mount_prefix}/{rel_path}".replace("//", "/") if rel_path else (mount_prefix or "/")
        try:
            st = os.lstat(full_path)
            ctx = find_context(rules, vpath, st.st_mode, default_ctx)
            if ctx == "<<none>>":
                return
            os.setxattr(full_path, b"security.selinux", ctx.encode("utf-8") + b"\x00", follow_symlinks=False)
            labeled += 1
        except OSError:
            errors += 1

    label_one(mount_root, "")
    for root, dirs, files in os.walk(mount_root, followlinks=False):
        rel_dir = os.path.relpath(root, mount_root)
        rel_dir = "" if rel_dir == "." else rel_dir
        for name in dirs + files:
            full_path = os.path.join(root, name)
            rel_path = os.path.join(rel_dir, name) if rel_dir else name
            label_one(full_path, rel_path)

    print(f"Applied SELinux file_contexts to {mount_prefix or '/'} ({labeled} entries labeled, {errors} errors)")


if __name__ == "__main__":
    main()
