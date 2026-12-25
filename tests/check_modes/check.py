"""Only the release setting may compile an optimized check.

Usage: check.py [--root DIR]

Reads mise.toml and every Python and shell file outside vendor, .agents and
tests/check_modes. Compiles nothing. Every failure names a rule (R1 to R7) and a place.

It finds literal text only: a flag built from pieces, or a `flags` variable with a wrong
value from outside `select`, gets past it, and review has to catch that.
"""
import argparse
import ast
from pathlib import Path
import re
import subprocess
import sys
import tomllib

VARIABLE = "ODIN_CHECK_RELEASE"
HELPER = "scripts/check_modes.py"
SKIP = ("vendor/", ".agents/", ".raven/", "tests/check_modes/")
# These build the Raven tools themselves, not a check.
EXEMPT_TASKS = ("build:cli", "build:port-raven")
RELEASE_TASK = {"env": {VARIABLE: "1"}, "run": "mise run test"}
OPTIMIZED = re.compile(r"-o:(speed|size|aggressive)")
ODIN = re.compile(r"(?<![\w-])odin +(build|test|run)(?![\w-])")
CALL = re.compile(r"(check_modes|odin_flags)\.py")
CHECKED_CALL = re.compile(r"\w+=\$\(python3 -B scripts/(check_modes|odin_flags)\.py[^()\n]*\) \|\| exit 2")
# Below these the scan missed part of the tree.
FLOORS = {"tasks": 25, "python odin commands": 40, "mise odin commands": 4, "helper users": 15}


def files(root):
    """Tracked files and new files git does not ignore, without links. A plain directory is walked."""
    if (root / ".git").exists():
        listed = subprocess.run(["git", "-C", str(root), "ls-files", "-z", "-co", "--exclude-standard"],
                                check=True, capture_output=True).stdout.decode().split("\0")
    else:
        listed = [p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()]
    return sorted(n for n in listed if n.endswith((".py", ".sh")) and n != HELPER and not n.startswith(SKIP)
                  and (root / n).is_file() and not (root / n).is_symlink())


def shell(failures, where, script, exempt=False):
    """R1, R2 and R4 for one mise script or shell file; the number of Odin commands."""
    commands = 0
    for number, line in enumerate(script.split("\n"), 1):
        if line.lstrip().startswith("#"):
            continue
        at = f"{where}:{number}"
        if OPTIMIZED.search(line):
            failures.append(f"R1 {at}: optimized build outside the helper")
        if CALL.search(CHECKED_CALL.sub("", line)):
            failures.append(f"R4 {at}: a helper call is not name=$(...) || exit 2")
        found = len(ODIN.findall(line))
        commands += found
        if found and not exempt and "$flag" not in line and "-o:none" not in line:
            failures.append(f"R2 {at}: odin command without a mode flag")
    return commands


def is_call(node, name):
    return (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == name
            and isinstance(node.func.value, ast.Name) and node.func.value.id == "check_modes")


def strings(node):
    return [n.value for n in ast.walk(node) if isinstance(n, ast.Constant) and isinstance(n.value, str)]


def has_flag(items, names):
    return any(isinstance(e, ast.Starred) and isinstance(e.value, ast.Name) and e.value.id in names
               for e in items) or any("-o:" in s for e in items for s in strings(e))


def python(failures, name, tree):
    """R1, R2 and R3 for one Python file; the number of Odin commands."""
    selected, released, ignored = set(), set(), set()
    for node in ast.walk(tree):
        if is_call(node, "select"):
            for argument in node.args:
                for child in ast.walk(argument):
                    selected.add(id(child))
                    if isinstance(child, ast.List) and not has_flag(child.elts, ("PLAIN",)):
                        failures.append(f"R3 {name}:{child.lineno}: a selected flag list has no mode flag")
        elif isinstance(node, ast.If) and is_call(node.test, "release"):
            released.update(id(child) for statement in node.body for child in ast.walk(statement))
        elif isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and node.body:
            if isinstance(node.body[0], ast.Expr) and isinstance(node.body[0].value, ast.Constant):
                ignored.add(id(node.body[0].value))
    commands = 0
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            if (node.value == "speed" or OPTIMIZED.search(node.value)) and id(node) not in selected | released | ignored:
                failures.append(f"R1 {name}:{node.lineno}: optimized mode outside the helper: {node.value[:60]!r}")
        elif isinstance(node, ast.List):
            words = [e.value if isinstance(e, ast.Constant) else None for e in node.elts]
            if any(a == "odin" and b in ("build", "test", "run") for a, b in zip(words, words[1:])):
                commands += 1
                if id(node) not in released and not has_flag(node.elts, ("PLAIN", "flags")):
                    failures.append(f"R2 {name}:{node.lineno}: odin command without a mode flag")
    return commands


def check(root):
    """(failures, counts) for the tree at root."""
    failures = []
    text = (root / "mise.toml").read_text()
    tasks = tomllib.loads(text).get("tasks", {})
    counts = dict.fromkeys(FLOORS, 0)
    counts["tasks"] = len(tasks)
    for name, task in tasks.items():
        run = task.get("run", [])
        for script in [run] if isinstance(run, str) else run:
            counts["mise odin commands"] += shell(failures, f"mise.toml {name}", script, name in EXEMPT_TASKS)
    release = tasks.get("test:release", {})
    if {k: v for k, v in release.items() if k != "description"} != RELEASE_TASK:
        failures.append(f"R6 mise.toml test:release: must set only {VARIABLE}=1 and run `mise run test`")
    if "verify:check-modes" not in tasks.get("test", {}).get("depends", []):
        failures.append("R6 mise.toml test: does not depend on verify:check-modes")
    # R5: the one mention in mise.toml is the env of test:release.
    if text.count(VARIABLE) != int(VARIABLE in release.get("env", {})):
        failures.append(f"R5 mise.toml: {VARIABLE} appears outside the env of test:release")
    for name in files(root):
        source = (root / name).read_text()
        for number, line in enumerate(source.split("\n"), 1):
            if VARIABLE in line:
                failures.append(f"R5 {name}:{number}: only the helper reads {VARIABLE}")
        if name.endswith(".sh"):
            shell(failures, name, source)
            continue
        try:
            tree = ast.parse(source, name)
        except SyntaxError as error:
            failures.append(f"R7 {name}: cannot be parsed: {error}")
            continue
        counts["python odin commands"] += python(failures, name, tree)
        counts["helper users"] += bool(re.search(r"^(import check_modes|from odin_flags import)\b", source, re.M))
    for key, floor in FLOORS.items():
        if counts[key] < floor:
            failures.append(f"R7 scan: saw {counts[key]} {key}, expected at least {floor}")
    return failures, counts


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    failures, counts = check(parser.parse_args().root)
    for failure in failures:
        print(failure)
    summary = ", ".join(f"{value} {key}" for key, value in counts.items())
    print(f"check-modes: {f'FAIL {len(failures)} findings' if failures else 'PASS'}: {summary}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
