Read .riela/workflows/smb-shift/README.md in full before acting. All scope, evidence and isolation requirements there apply. Review changes under odin/smb. Write only odin/smb/review.md.

Check the full diff and actual fresh verification log against baseline, design and proofs. Reject omitted cases, unexecuted checks and false positive controls. Write only review.md with precise findings and verdict.
Return only adapter JSON {"when":{"approved":false},"payload":{"findings":"actionable findings"}} using true only on explicit approval.

All reports, design and proof files are in odin/smb/.

Follow Fewer runs in AGENTS.md: reuse logs that are newer than their inputs.
