#!/usr/bin/env python3
"""Executable controls for odin/smb.

Stages an isolated copy of the package under the fresh directory given
on the command line, then:

* evaluates every `vectors` row of proofs/Shifter.lean in a scratch
  copy with appended #eval rows and compares the ordered exact tuples
  against a test driver driven by the production helpers and real
  process/flush/snapshot calls;
* runs the native Odin suite clean (none, and speed in the release
  check) with vector comparison in each mode, and in the release check
  only, the staged bench package at `-vet -o:speed` requiring its three
  timing lines;
* applies one phase/bin mutation (destination <= half becomes < half)
  and one streaming-transition mutation (hop padding h-p becomes
  h-p-1), each requiring a precise intended failure (never a compile
  error, crash or timeout) followed by a restored pass;
* corrupts one intermediate replay observation and requires the
  replay runner to reject it at that exact step, then pass again on
  the restored trace.

The workspace sources are never modified. Prints SMB_CONTROLS_OK
exactly once on success.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PKG_SRC = ROOT / "odin" / "smb"
MX = ["mise", "exec", "--"]
CRASH_MARKERS = ("panic", "segmentation", "sigsegv", "sigabrt",
                 "runtime error", "compilation failed")

EVAL_ROWS = [
    ("advance_4_0_0", "Shifter.advance 4 0 0"),
    ("advance_4_3_1", "Shifter.advance 4 3 1"),
    ("advance_4_3_10", "Shifter.advance 4 3 10"),
    ("advance_1_0_3", "Shifter.advance 1 0 3"),
    ("rover_8192_256_255", "Shifter.rover 8192 256 255"),
    ("flush_8_4_1_14", "Shifter.flush 8 4 1 14 true"),
    ("flush_8_4_1_15", "Shifter.flush 8 4 1 15 true"),
    ("tail_8_4_0_true", "Shifter.tailCount 8 4 0 true"),
    ("tail_8192_1_0_true", "Shifter.tailCount 8192 1 0 true"),
    ("destination_8_4", "Shifter.destination 8 4"),
    ("destination_8_5", "Shifter.destination 8 5"),
    ("butterfly_4096_2048_2047", "Shifter.butterfly 4096 2048 2047"),
    ("append_bit_4095_1", "Shifter.appendBit 4095 1"),
    ("source_slot_8192_8191", "Shifter.sourceSlot 8192 8191"),
]

DRIVER_SRC = r'''package smb

import "core:fmt"
import "core:testing"

vec_b2s :: proc(b: bool) -> string {
	return "true" if b else "false"
}

@(test)
vectors_driver :: proc(t: ^testing.T) {
	cfg84 := Config{frame = 8, osamp = 2, shift = 1, sample_rate = 44100}
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 4)
		defer delete(z)
		o := make([]f32, 4)
		defer delete(o)
		_, hops, _ := process(&sh, z[:0], o[:0])
		snap, _ := snapshot(&sh)
		fmt.printf("VEC advance_4_0_0 %d,%d\n", hops, snap.slot)
		if hops != 0 || snap.slot != 0 {
			testing.expect(t, false, "advance_4_0_0 mismatch")
			return
		}
	}
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 4)
		defer delete(z)
		o := make([]f32, 4)
		defer delete(o)
		_, _, _ = process(&sh, z[:3], o[:3])
		_, hops, _ := process(&sh, z[:1], o[:1])
		snap, _ := snapshot(&sh)
		fmt.printf("VEC advance_4_3_1 %d,%d\n", hops, snap.slot)
		if hops != 1 || snap.slot != 0 {
			testing.expect(t, false, "advance_4_3_1 mismatch")
			return
		}
	}
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 16)
		defer delete(z)
		o := make([]f32, 16)
		defer delete(o)
		_, _, _ = process(&sh, z[:3], o[:3])
		_, hops, _ := process(&sh, z[:10], o[:10])
		snap, _ := snapshot(&sh)
		fmt.printf("VEC advance_4_3_10 %d,%d\n", hops, snap.slot)
		if hops != 3 || snap.slot != 1 {
			testing.expect(t, false, "advance_4_3_10 mismatch")
			return
		}
	}
	{
		sh, work := make_shifter(t, Config{frame = 2, osamp = 2, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 3)
		defer delete(z)
		o := make([]f32, 3)
		defer delete(o)
		_, hops, _ := process(&sh, z, o)
		snap, _ := snapshot(&sh)
		fmt.printf("VEC advance_1_0_3 %d,%d\n", hops, snap.slot)
		if hops != 3 || snap.slot != 0 {
			testing.expect(t, false, "advance_1_0_3 mismatch")
			return
		}
	}
	{
		sh, work := make_shifter(t, Config{frame = 8192, osamp = 32, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 255)
		defer delete(z)
		o := make([]f32, 255)
		defer delete(o)
		_, _, _ = process(&sh, z, o)
		snap, _ := snapshot(&sh)
		lat, _ := latency(&sh)
		fmt.printf("VEC rover_8192_256_255 %d\n", lat + snap.slot)
		if lat + snap.slot != 8191 {
			testing.expect(t, false, "rover_8192_256_255 mismatch")
			return
		}
	}
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 16)
		defer delete(z)
		o := make([]f32, 16)
		defer delete(o)
		_, _, _ = process(&sh, z[:1], o[:1])
		w, _, st := flush(&sh, o[:14])
		snap, _ := snapshot(&sh)
		fmt.printf("VEC flush_8_4_1_14 %s,%d,%d,%s\n", vec_b2s(st == .Ok), w, snap.slot, vec_b2s(snap.dirty))
		if st == .Ok || w != 0 || snap.slot != 1 || !snap.dirty {
			testing.expect(t, false, "flush_8_4_1_14 mismatch")
			return
		}
		w, _, st = flush(&sh, o[:15])
		snap, _ = snapshot(&sh)
		fmt.printf("VEC flush_8_4_1_15 %s,%d,%d,%s\n", vec_b2s(st == .Ok), w, snap.slot, vec_b2s(snap.dirty))
		if st != .Ok || w != 15 || snap.slot != 0 || snap.dirty {
			testing.expect(t, false, "flush_8_4_1_15 mismatch")
			return
		}
	}
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 4)
		defer delete(z)
		o := make([]f32, 4)
		defer delete(o)
		_, _, _ = process(&sh, z, o)
		p, _ := pending(&sh)
		fmt.printf("VEC tail_8_4_0_true %d\n", p)
		if p != 12 {
			testing.expect(t, false, "tail_8_4_0_true mismatch")
			return
		}
	}
	{
		sh, work := make_shifter(t, Config{frame = 8192, osamp = 8192, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 1)
		defer delete(z)
		o := make([]f32, 1)
		defer delete(o)
		_, _, _ = process(&sh, z, o)
		p, _ := pending(&sh)
		fmt.printf("VEC tail_8192_1_0_true %d\n", p)
		if p != 16383 {
			testing.expect(t, false, "tail_8192_1_0_true mismatch")
			return
		}
	}
	{
		d, ok := destination_bin(8, 4)
		if ok {
			fmt.printf("VEC destination_8_4 some %d\n", d)
		} else {
			fmt.printf("VEC destination_8_4 none\n")
		}
		if !ok || d != 4 {
			testing.expect(t, false, "destination_8_4 mismatch")
			return
		}
		d2, ok2 := destination_bin(8, 5)
		if ok2 {
			fmt.printf("VEC destination_8_5 some %d\n", d2)
		} else {
			fmt.printf("VEC destination_8_5 none\n")
		}
		if ok2 {
			testing.expect(t, false, "destination_8_5 mismatch")
			return
		}
	}
	{
		a0, a1, b0, b1 := butterfly_indices(4096, 2048, 2047)
		fmt.printf("VEC butterfly_4096_2048_2047 (%d,%d),%d,%d\n", a0, a1, b0, b1)
		if a0 != 12286 || a1 != 12287 || b0 != 16382 || b1 != 16383 {
			testing.expect(t, false, "butterfly_4096_2048_2047 mismatch")
			return
		}
	}
	{
		v := append_bit(4095, 1)
		fmt.printf("VEC append_bit_4095_1 %d\n", v)
		if v != 8191 {
			testing.expect(t, false, "append_bit_4095_1 mismatch")
			return
		}
	}
	{
		v := source_slot(8192, 8191)
		fmt.printf("VEC source_slot_8192_8191 %d\n", v)
		if v != 16383 {
			testing.expect(t, false, "source_slot_8192_8191 mismatch")
			return
		}
	}
}
'''


class ControlsFail(Exception):
    pass


def check(cond, msg):
    if not cond:
        raise ControlsFail(msg)


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def run_cmd(evidence, name, cmd, cwd, timeout=900):
    log = evidence / f"{name}.log"
    try:
        p = subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True,
                           timeout=timeout)
        rc, text = p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode(errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err = exc.stderr.decode(errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        rc, text = 124, f"TIMEOUT after {timeout}s\n{out}{err}"
    except FileNotFoundError as exc:
        rc, text = 127, f"missing tool: {exc}"
    log.write_text("$ " + " ".join(cmd) + f"\ncwd={cwd}\nexit={rc}\n{text}")
    return rc, text, log


def has_crash(text):
    low = text.lower()
    return any(m in low for m in CRASH_MARKERS)


def norm(value):
    return re.sub(r"\s+", "", value)


def parse_lean(text):
    rows = []
    for line in text.splitlines():
        m = re.match(r'^\("([^"]+)",\s*(.*)\)\s*$', line.strip())
        if m:
            rows.append((m.group(1), norm(m.group(2))))
    return rows


def parse_vec(text):
    rows = []
    for line in text.splitlines():
        m = re.match(r"^VEC (\S+) (.+)$", line.strip())
        if m:
            rows.append((m.group(1), norm(m.group(2))))
    return rows


def suite(evidence, stage, name, mode):
    out_bin = evidence / f"unit-{name}"
    # Run from ROOT with the absolute staged-package path: mise only
    # resolves the pinned tools (odin/quint/lean) from a directory
    # under the workspace config, and the stage lives outside it.
    cmd = MX + ["odin", "test", str(stage / "odin" / "smb"), "-vet", f"-o:{mode}",
                "-define:ODIN_TEST_RANDOM_SEED=12345",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                f"-out:{out_bin}"]
    return run_cmd(evidence, f"suite-{name}", cmd, ROOT, timeout=1200)


def require_suite_pass(evidence, stage, name, mode="none"):
    rc, text, log = suite(evidence, stage, name, mode)
    check(rc == 0 and not has_crash(text),
          f"suite {name} ({mode}) failed exit={rc} log={log}")
    m = re.search(r"Finished ([1-9]\d*) tests?", text)
    check(m is not None, f"suite {name} ({mode}) lacks pass evidence log={log}")
    return text


def require_vec_match(lean_rows, text, where):
    vec = parse_vec(text)
    check([i for i, _ in vec] == [i for i, _ in lean_rows],
          f"vector ids mismatch at {where}: {vec}")
    check(vec == lean_rows,
          f"vector values mismatch at {where}: vec={vec} lean={lean_rows}")


def apply_mutation(stage_smb, pristine, anchor, repl, label):
    text = pristine.decode()
    check(text.count(anchor) == 1,
          f"mutation {label}: anchor not unique ({text.count(anchor)})")
    stage_smb.write_text(text.replace(anchor, repl))


def run_all(evidence):
    evidence.mkdir(parents=True, exist_ok=True)
    workspace_hash = sha256(PKG_SRC / "smb.odin")
    stage = evidence / "stage"
    stage.mkdir(exist_ok=True)
    dest = stage / "odin" / "smb"
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(PKG_SRC, dest,
                    ignore=shutil.ignore_patterns("__pycache__", "*.log"))
    link = stage / "quint-odin"
    if not link.exists():
        link.symlink_to(ROOT / "quint-odin", target_is_directory=True)
    stage_smb = dest / "smb.odin"
    pristine = stage_smb.read_bytes()
    pristine_hash = hashlib.sha256(pristine).hexdigest()

    # Lean differential rows evaluated from a scratch copy.
    scratch = evidence / "ShifterEval.lean"
    eval_text = (PKG_SRC / "proofs" / "Shifter.lean").read_text()
    for row_id, expr in EVAL_ROWS:
        eval_text += f'\n#eval ("{row_id}", {expr})\n'
    scratch.write_text(eval_text)
    rc, text, log = run_cmd(evidence, "lean-eval", MX + ["lean", str(scratch)], ROOT)
    check(rc == 0, f"lean eval failed exit={rc} log={log}")
    lean_rows = parse_lean(text)
    check([i for i, _ in lean_rows] == [i for i, _ in EVAL_ROWS],
          f"lean rows mismatch: {lean_rows} log={log}")
    check(len(lean_rows) == 14, f"lean row cardinality {len(lean_rows)} != 14")

    # Production vectors driver (staged copy only, same package).
    (dest / "vectors_driver_test.odin").write_text(DRIVER_SRC)

    # Clean baseline: every planned build mode, vector comparison.
    for mode in check_modes.modes():
        name = "clean" if mode == "none" else f"clean-{mode}"
        require_vec_match(lean_rows, require_suite_pass(evidence, stage, name, mode), name)

    # Benchmark diagnostics from the staged copy (-vet -o:speed):
    # exactly the three bench lines, no speedup claim.
    if check_modes.release():
        bench_bin = evidence / "bench-speed"
        rc, text, log = run_cmd(
            evidence, "bench-build",
            MX + ["odin", "build", str(stage / "odin" / "smb" / "bench"),
                  "-vet", "-o:speed", f"-out:{bench_bin}"],
            ROOT)
        check(rc == 0 and not has_crash(text),
              f"bench build failed exit={rc} log={log}")
        rc, text, log = run_cmd(evidence, "bench-speed", [str(bench_bin)], stage)
        check(rc == 0 and not has_crash(text),
              f"bench run failed exit={rc} log={log}")
        bench_lines = re.findall(
            r"^bench name=(\S+) samples=\d+ iterations=\d+ "
            r"hops_per_iter=\d+ median_ms=\d+\.\d+ p99_ms=\d+\.\d+ "
            r"max_ms=\d+\.\d+$", text, re.MULTILINE)
        check(bench_lines == ["c1_1024_4", "c2_2048_8", "small_256_1"],
              f"bench lines mismatch: {bench_lines} log={log}")
    else:
        print(f"SKIP smb-bench: runs only with {check_modes.VARIABLE}=1", flush=True)

    # Replay baseline from the staged copy.
    itf_dir = evidence / "itf"
    itf_dir.mkdir(exist_ok=True)
    rc, text, log = run_cmd(
        evidence, "quint-gen",
        MX + ["quint", "run", str(stage / "odin" / "smb" / "stream.qnt"),
              "--backend=rust",
              "--invariant=safe", "--max-samples=3", "--n-traces=3",
              "--max-steps=30", "--seed=12345", "--verbosity=1",
              f"--out-itf={itf_dir}/{{seq}}.itf.json"], ROOT)
    check(rc == 0, f"quint generation failed exit={rc} log={log}")
    traces = sorted(itf_dir.glob("*.itf.json"))
    check(len(traces) == 3, f"expected 3 fresh traces got {len(traces)}")
    replay_bin = evidence / "replay-bin"
    # No -vet here: it also vets the upstream quint-odin import, whose
    # unused-import/shadowing diagnostics fail the build (the Raven
    # runner builds replay/ without -vet, as in the 100-trace check).
    rc, text, log = run_cmd(
        evidence, "replay-build",
        MX + ["odin", "build", str(stage / "odin" / "smb" / "replay"),
              f"-out:{replay_bin}", *PLAIN],
        ROOT)
    check(rc == 0, f"replay build failed exit={rc} log={log}")
    rc, text, log = run_cmd(evidence, "replay-clean",
                            [str(replay_bin)] + [str(p) for p in traces], stage)
    check(rc == 0 and text.count("Replayed 3 traces") == 1,
          f"clean replay failed exit={rc} log={log}")

    # Mutation 1: phase/bin decision (destination boundary).
    apply_mutation(stage_smb, pristine, "candidate <= n / 2",
                   "candidate < n / 2", "phase-bin")
    rc, text, log = suite(evidence, stage, "mutant-bin", "none")
    check(rc != 0 and rc != 124 and not has_crash(text)
          and re.search(r"Finished [1-9]\d* tests? in .*[1-9]\d* tests? failed\.", text)
          and any(m in text for m in ("destination_8_4 mismatch",
                                      "VEC destination_8_4 none")),
          f"phase/bin mutation lacked precise failure exit={rc} log={log}")
    stage_smb.write_bytes(pristine)
    check(sha256(stage_smb) == pristine_hash, "restore after bin mutation failed")
    restored_text = require_suite_pass(evidence, stage, "restored-bin", "none")
    require_vec_match(lean_rows, restored_text, "restored-bin")

    # Mutation 2: streaming transition (hop padding boundary).
    apply_mutation(stage_smb, pristine, "pad_value = h - p",
                   "pad_value = h - p - 1", "streaming")
    rc, text, log = suite(evidence, stage, "mutant-stream", "none")
    markers = ("flush_8_4_1_14 mismatch", "flush_8_4_1_15 mismatch",
               "tail_8_4_0_true mismatch", "tail_8192_1_0_true mismatch",
               "VEC flush_8_4_1_14 true,14,0,false")
    check(rc != 0 and rc != 124 and not has_crash(text)
          and re.search(r"Finished [1-9]\d* tests? in .*[1-9]\d* tests? failed\.", text)
          and any(m in text for m in markers),
          f"streaming mutation lacked precise failure exit={rc} log={log}")
    stage_smb.write_bytes(pristine)
    check(sha256(stage_smb) == pristine_hash, "restore after stream mutation failed")
    restored_text = require_suite_pass(evidence, stage, "restored-stream", "none")
    require_vec_match(lean_rows, restored_text, "restored-stream")

    # Mutation 3: corrupted intermediate replay observation.
    doc = json.loads(traces[0].read_text())
    states = doc["states"]
    idx = next((i for i in range(2, len(states))
                if isinstance(states[i].get("slot"), dict)), None)
    check(idx is not None, "no intermediate replay state to corrupt")
    corrupt = json.loads(json.dumps(doc))
    slot_val = corrupt["states"][idx]["slot"]["#bigint"]
    corrupt["states"][idx]["slot"]["#bigint"] = str(int(slot_val) + 1)
    corrupt_path = evidence / "corrupt.itf.json"
    corrupt_path.write_text(json.dumps(corrupt))
    rc, text, log = run_cmd(evidence, "replay-corrupt",
                            [str(replay_bin), str(corrupt_path)], stage)
    check(rc == 1 and not has_crash(text)
          and f"step {idx} " in text and "field slot:" in text,
          f"corrupt replay not rejected precisely at step {idx} exit={rc} log={log}")
    rc, text, log = run_cmd(evidence, "replay-restored",
                            [str(replay_bin), str(traces[0])], stage)
    check(rc == 0 and "Replayed 1 traces" in text,
          f"restored replay failed exit={rc} log={log}")

    # Final isolation: workspace source untouched, staged source restored.
    check(sha256(PKG_SRC / "smb.odin") == workspace_hash,
          "workspace smb.odin changed during controls")
    check(sha256(stage_smb) == pristine_hash, "staged smb.odin not restored")


def main():
    if len(sys.argv) != 2:
        print("usage: controls.py <fresh evidence dir>", file=sys.stderr)
        return 2
    try:
        run_all(Path(sys.argv[1]).resolve())
    except ControlsFail as exc:
        print(f"SMB_CONTROLS_FAIL {exc}", file=sys.stderr)
        return 1
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"SMB_CONTROLS_FAIL {exc}", file=sys.stderr)
        return 1
    print("SMB_CONTROLS_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
