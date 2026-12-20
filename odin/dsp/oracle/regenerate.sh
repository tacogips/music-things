#!/bin/sh
set -eu
# Run from the repository root. Only these two files are read from the reference.
rev=fd3d57a20411a9884e01310d8dfc867d1c63ee2f
tmp=$(mktemp -d "${TMPDIR:-/tmp}/dsp-oracle.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
git show "$rev:crates/music-things-dsp/src/sample_view.rs" > "$tmp/sample_view.rs"
git show "$rev:crates/music-things-dsp/src/prim.rs" > "$tmp/prim.rs"
cp odin/dsp/oracle/generate.rs "$tmp/main.rs"
mkdir -p .raven/music-dsp
rustc --edition=2021 -Awarnings "$tmp/main.rs" -o .raven/music-dsp/oracle-generate
 .raven/music-dsp/oracle-generate > "$tmp/data.csv"
cp "$tmp/data.csv" odin/dsp/oracle/data.csv
