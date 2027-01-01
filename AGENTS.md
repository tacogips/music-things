# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
Keep generated traces and binaries in the directory that `raven home` prints. Check in a minimized failing
trace under tests when it becomes a regression test.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

Use the [Odin package design skill](.agents/skills/odin-package-design/SKILL.md)
for package boundaries. Keep runtime code independent of verification tooling.
Run `mise run builds:prepare` after initializing the pinned Raven submodule.
Use `mise run verify:formal` for the project plan and `mise exec -- raven verify --list`
to inspect it. Use `mise run build:cli` and `bin/raven` for application checks.
Check finite models with `raven quint verify` and witnesses and mutants with
`raven quint refute`. Confirm Veil readiness with `raven veil install --check`.
Remove an old `.raven` link with `raven builds unlink`.
Run `mise run prepare:rt-model` after editing `odin/rt/core`.

## Fewer runs

- While coding: `odin check` and the tests of the changed package.
- Part finished: only its models and proofs, `raven verify PATH`.
- Review: read the logs. Repeat only what is missing, failed or outdated.
- Same inputs, options and Raven commit already passed: reuse the result.
- Complete suite, `mise run test`: once, before the merge.

Checks compile with `-o:none`. Only `ODIN_CHECK_RELEASE=1` adds optimized builds, and only `scripts/check_modes.py` reads it.
Run `mise run test:release` before a release; product builds and benchmarks keep `-o:speed`.

## Time budget

A slow check is a defect of the check. On an otherwise idle machine the complete
test takes at most 30 minutes, at most 10 when nothing changed, and one task at
most 5. When a check exceeds this, measure what its time is spent on and remove
work before running more of it in parallel. State the cause in the report.

- After a failure repeat only the checks that failed or whose inputs changed. A
  script or agent workflow that retries follows the same rule.
- Every model and proof runs through one `raven verify`, never one after another
  in a list of commands, and never again in a second task.
- Compile a package once for each set of compile-time flags and select its tests
  at run time.
- Injected faults prove that a check can fail. Run them when that check changed,
  on request, and before a release, not in the complete test.
- Count whole test runs, builds and agents of all checkouts together when choosing
  how many run at once. A large Odin build uses every core and several gigabytes.
- One whole test of a repository at a time on a machine. An agent never starts one
  to prove its own change, and it leaves no process behind.
- Before the whole test look for fault controls whose text the change removed. This
  takes seconds, and the whole test would find them an hour later.
- Take the number and names of tests from the source. Never write a fixed count
  that every new test has to change.
- Run the complete test of a joined branch before the next branch is joined.
- A whole test reports failures while it runs. Do not call a running test clean
  because its log shows none yet.
- The commit message of a repair has lines `Problem:`, `Cause:`, `Fix:` and
  `Checked:`, with numbers before and after and with what was not checked.
