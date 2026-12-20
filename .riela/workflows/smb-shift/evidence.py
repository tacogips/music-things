import os, stat, hashlib

def snapshot(root, paths, excluded=()):
    """Include uncommitted work and file replacements, even with identical bytes."""
    result = {}

    def visit(path):
        if str(path.relative_to(root)) in excluded:
            return
        before = path.lstat()
        if stat.S_ISDIR(before.st_mode):
            for child in path.iterdir():
                if child.name not in {".git", ".raven", "__pycache__"}:
                    visit(child)
            return
        if stat.S_ISLNK(before.st_mode):
            # The Odin facade and Lean tools point into the vendor trees,
            # whose contents are included separately.
            data = os.fsencode(os.readlink(path))
        elif stat.S_ISREG(before.st_mode):
            data = path.read_bytes()
        else:
            raise ValueError(f"unexpected verification input {path}")
        if path.lstat().st_ctime_ns != before.st_ctime_ns:
            raise ValueError(f"input changed during snapshot {path}")
        result[str(path.relative_to(root))] = (before.st_ino, before.st_ctime_ns,
                                               hashlib.sha256(data).hexdigest())

    for name in paths:
        visit(root / name)
    return result


def unchanged(before, after):
    changed = sorted(key for key in before.keys() | after.keys()
                     if before.get(key) != after.get(key))
    if changed:
        raise ValueError("inputs changed during verification: " + ", ".join(changed[:10]))
