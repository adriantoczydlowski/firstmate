# Documentation audiences

[`documentation-audiences.json`](documentation-audiences.json) is the machine-consumed classification owner for every maintained prose surface.
`bin/fm-doc-audience-check.sh` validates exact inventory coverage, README setup routing, required owner pointers, local link targets, and always-loaded byte ceilings.
Audience metadata is centralized there rather than copied into front matter on every page.

The audience classes have one placement purpose each:

- `public-product` introduces the product or provides standalone public material.
- `operator-current` explains current behavior, setup, supported limits, stable invariants, concise rationale, and current verification entry points.
- `operator-example` is copyable current setup material.
- `maintainer-architecture` explains stable ownership, extension points, mechanism boundaries, and safety rationale for contributors.
- `maintainer-verification` records repeatable evidence for an active guarantee and may include dates, versions, exact commands, and exact output.
- `agent-runtime` is loaded or rendered as an operating contract for Firstmate agents rather than read as product documentation.

The knowledge-placement policy is owned by [`firstmate-coding-guidelines`](../.agents/skills/firstmate-coding-guidelines/SKILL.md).
Task-specific chronology, delivery transcripts, temporary paths, branches, failed hypotheses, and one-off process identifiers stay in private task reports or PR evidence by default.
Before removing that evidence from a tracked page, distill every unique current fact into its classified owner and retain a focused regression pointer.

Run the structural check directly with:

```sh
bin/fm-doc-audience-check.sh
```

The check intentionally does not lint dates, versions, commands, paths, incident language, or transcript-like prose.
Those forms are legitimate in maintainer verification and require semantic review rather than keyword heuristics.
House prose style, one sentence per line and no em dash, is enforced separately by `bin/fm-style-check.sh`.
For every changed prose surface, review its audience, authoritative owner, current relevance, evidence destination, and unique safety facts, then repeat that review over the complete branch diff after all fixes.

## Always-loaded byte ceilings

The inventory's `alwaysLoadedByteBudgets` caps the byte size of an always-loaded agent contract, and the check fails naming the size, the ceiling, and the remediation.
`AGENTS.md` is capped at 45,000 bytes, which the startup-memory estimate `ceil(UTF-8 bytes / 3)` ([`configuration.md`](configuration.md#startup-memory-budget-configstartup-memory-budget)) puts at 15,000 tokens: twice the default 7,500-token budget for the three startup memory files combined.
Every primary and secondmate session pays that contract in full, so it gets a fixed multiple of the memory budget rather than an unbounded allowance.
A ship or scout launched into a worktree of the firstmate repository skips it on Claude Code and Codex, because its brief's worker role contract replaces the supervisor contract and the load only adds cost and a conflicting identity; `bin/fm-spawn.sh` owns the launch flags, and [`verification/runtime-backends.md`](verification/runtime-backends.md#firstmate-repo-worker-contract-skip) records the per-harness proof and the measured saving of about 15,000 tokens per Claude Code session.
A firstmate-repo worker on any other harness still pays the full contract until that harness's skip is proven the same way.
The ceiling leaves little headroom on purpose: an addition beyond a few lines is paid for by moving conditional detail out under the knowledge-placement tree in [`firstmate-coding-guidelines`](../.agents/skills/firstmate-coding-guidelines/SKILL.md), not by raising the number.
Raise a ceiling only with a stated reason in the same change.

Skill descriptions are the other always-loaded half: every harness that loads the project skills lists each skill's description in every session, because the descriptions are the trigger index.
The inventory's `skillDescriptionByteBudget` caps the descriptions joined together at 7,600 bytes, about 2,534 estimated tokens, which was their measured size of 7,290 bytes plus a margin of about four percent when the ceiling was set.
`bin/fm-skill-check.sh` enforces it together with each skill's required metadata and the generated index in `agent-skill-trigger-index`, and its header owns how the size is measured.
A new or longer description is paid for by trimming another description to its load trigger, not by raising the number.
