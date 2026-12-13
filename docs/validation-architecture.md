# Validation architecture

This page maps every kind of check Firstmate relies on to one of six validation layers and names the file that owns each check.
It is a map, not a second owner: each linked file states its own contract, and this page only says where that contract sits and why it sits there.
The principle behind it is stated in [`VISION.md`](../VISION.md#scripts-own-the-mechanics-agents-own-the-judgment) and made a coding rule in the [`firstmate-coding-guidelines`](../.agents/skills/firstmate-coding-guidelines/SKILL.md) skill's "Compatibility and enforcement" section: prefer deterministic enforcement over agent memory.

## The six layers

The layers are ordered by cost per check, cheapest first.

| Layer | What belongs here | What a check costs |
|---|---|---|
| 1. Codebase shape | Interfaces that cannot be misused, commands that refuse instead of guessing, one owner per contract, generated rather than hand-written artifacts | Paid once as a design or refactor, then free and always on |
| 2. Static analysis | Linters, type checks, schema and structure validators, repository invariants in CI | CPU seconds, no tokens, deterministic, applies to every contributor |
| 3. Verification | Behavior tests, live guards against real vendor tools, required merge checks | CPU minutes, no tokens to run, deterministic once written |
| 4. Runtime and observability | Wakes, polls, health and cost monitors, event records | Infrastructure plus handling; catches what tests could not foresee, and every signal can be a trigger |
| 5. Prose and evals | `AGENTS.md`, skills, briefs, review instructions, and evals that prove them | Tokens in every session that loads them, and only effective when loaded and obeyed |
| 6. Human review | Merge authority, product and taste calls, destructive or irreversible decisions | The captain's time, the most expensive check |

A layer-5 rule binds only an agent that loaded and followed it, while a layer-2 check also binds a contributor who never read the rule.
A layer-6 review should be spent on judgment, never on finding a defect a higher layer could have caught.

## Precondition: do not automate a bad loop

Firstmate is itself a trigger plus a loop: captain messages, wakes, PR polls, and process-event sources trigger work, and the brief, worker, validation pipeline, PR, merge authority, and cleanup form the loop.
Putting a loop behind a trigger is worth it only when the loop is high-trust, meaning the agent's environment finds its mistakes and the captain is not the one finding them.
Automating a low-trust loop only produces more work for the captain to reject.

Firstmate's switch for that trust is a project's `+yolo` posture, which lets firstmate merge green, in-scope work itself; the [`project-management`](../.agents/skills/project-management/SKILL.md) skill owns the posture and `AGENTS.md` section 7 owns merge authority.
Turning `+yolo` on is a captain decision with no measured threshold today: the [fleet ledger](fleet-ledger.md) records task events, but nothing yet reports first-pass success, rework rounds, or captain interventions per project.

## Push checks upward

For every recurring review comment, prompt correction, or prose rule, place the check on the highest layer that can hold it:

1. If the code can make the mistake impossible, change the shape.
2. If a linter or validator can detect it, write the rule.
3. If a test, live guard, or measurement can detect it, write the check.
4. If only runtime signals can detect it, add the monitor and consider making it a wake.
5. Only then write it as prose, keep the always-loaded part to a trigger line, and prove it with an eval where failure is costly.
6. Leave to the captain only what needs judgment.

When an agent makes a mistake, fix it with a lasting mechanism on the highest feasible layer rather than a one-off correction.
A prose rule that already has a code backstop stays only as a short reminder at the point where forgetting it is costly.
The knowledge-placement tree in [`firstmate-coding-guidelines`](../.agents/skills/firstmate-coding-guidelines/SKILL.md) decides where the prose itself goes once a rule must stay prose.

## Where Firstmate's checks live

Each entry names the check and its owner; the owner's header, help, or section holds the contract.

### 1. Codebase shape

- Steering cannot resolve against the wrong home: [`bin/fm-send.sh`](../bin/fm-send.sh) refuses without an explicit `FM_HOME`.
- Project work cannot start in the primary checkout: [`bin/fm-spawn.sh`](../bin/fm-spawn.sh) refuses unless the task path is a distinct isolated worktree.
- Unlanded work cannot be torn down: [`bin/fm-teardown.sh`](../bin/fm-teardown.sh) owns the landed-work test and refuses.
- A red or unreported PR cannot be merged on the normal path: [`bin/fm-pr-merge.sh`](../bin/fm-pr-merge.sh) re-reads every merge condition at merge time, and [`bin/fm-merge-local.sh`](../bin/fm-merge-local.sh) guards local-only landing.
- An agent co-author trailer cannot reach a commit: [`bin/fm-git-strip-ai-trailers.sh`](../bin/fm-git-strip-ai-trailers.sh) strips it in a per-task commit-msg hook.
- A validation-pipeline agent cannot drive the real fleet: [`bin/fm-gate-refuse-lib.sh`](../bin/fm-gate-refuse-lib.sh), plus `disable_project_settings` in [`.no-mistakes.yaml`](../.no-mistakes.yaml); [architecture](architecture.md#no-mistakes-gate-authority-boundary) owns the boundary.
- Pre-tool and turn-end guards remove a family of primary-session footguns: the [cd guard](cd-guard.md), [subagent guard](subagent-guard.md), [watcher-arm check](arm-pretool-check.md), and [turn-end guard](turnend-guard.md).
- A stale status line cannot pass for current state: [`bin/fm-crew-state.sh`](../bin/fm-crew-state.sh) reads the authoritative sources instead.
- Worker briefs and their lifecycle contract are generated, not hand-written: [`bin/fm-brief.sh`](../bin/fm-brief.sh).
- Runtime backends sit behind one dispatcher, [`bin/fm-backend.sh`](../bin/fm-backend.sh), described in [architecture](architecture.md#runtime-session-backends).
- One owner per contract is the [`firstmate-coding-guidelines`](../.agents/skills/firstmate-coding-guidelines/SKILL.md) one-owner rule.

Cross-script contracts such as status lines, meta files, and inbox records are string protocols in Bash, so their correctness rests on layer 3 rather than on types.

### 2. Static analysis

- Shell lint with one pinned ShellCheck version, workflow lint with pinned actionlint, and the backend-purity check: [`bin/fm-lint.sh`](../bin/fm-lint.sh), the single lint owner that CI and the pipeline's lint step both run; [`CONTRIBUTING.md`](../CONTRIBUTING.md#repo-conventions) gives the entry points.
- Pi TypeScript extensions are type-checked against supported Pi releases: [`tests/fm-pi-primary-types.test.sh`](../tests/fm-pi-primary-types.test.sh), run in the same lint step.
- JavaScript, TypeScript, and Python syntax, plus a type check of the runtime JavaScript that holds the pre-tool guards' command policies: [`bin/fm-lint-nonshell.sh`](../bin/fm-lint-nonshell.sh), run in the same lint step.
- Documentation classification, link targets, owner pointers, and always-loaded byte ceilings: [`bin/fm-doc-audience-check.sh`](../bin/fm-doc-audience-check.sh), with [documentation audiences](documentation-audiences.md) owning the policy.
- House style, meaning one sentence per line and no em dash in Markdown and no `bin/` source-byte reads in tests: [`bin/fm-style-check.sh`](../bin/fm-style-check.sh), run by the `invariants` job, with its header owning the exact rules.
- Repository invariants such as the `CLAUDE.md` pointer file, the `.claude/skills` symlink, and untracked personal fleet paths: the `invariants` job in [`.github/workflows/ci.yml`](../.github/workflows/ci.yml).

TypeScript outside the Pi extensions gets the syntax check only.

### 3. Verification

- Behavior suites under `tests/` exercise real processes and fixtures through public interfaces: [`tests/lib.sh`](../tests/lib.sh) and [`tests/fixtures.sh`](../tests/fixtures.sh), with [`CONTRIBUTING.md`](../CONTRIBUTING.md#development) owning test conventions.
- One runner owns selection, lanes, and concurrency: [`bin/fm-test-run.sh`](../bin/fm-test-run.sh); [portable shards](fm-test-portable-shards.md) owns partitioning, and [test isolation proof](fm-test-isolation-proof.md) proves concurrent suites stay isolated.
- CI runs every suite across portable, Herdr, herdr-core, and stock macOS Bash lanes, a coverage guard proves the lanes cover the whole inventory, and one `Full suite` verdict blocks merges: [`.github/workflows/ci.yml`](../.github/workflows/ci.yml).
- Harness-dependent checks need both a portable regression and a live guard against the real vendor tool: the `firstmate-coding-guidelines` "Harness-dependent checks" section owns the rule, `fm_live_gate` in [`tests/lib.sh`](../tests/lib.sh) owns live gating, and [runtime-backends verification](verification/runtime-backends.md) records dated results.
- Every pull request passes the no-mistakes pipeline, whose test step runs targeted, intent-driven validation and publishes evidence: [`.no-mistakes.yaml`](../.no-mistakes.yaml); a required check proves the pipeline ran: [`.github/workflows/no-mistakes-required.yml`](../.github/workflows/no-mistakes-required.yml).

Verification is example-based, plus property-based suites for the status-line, steering-inbox, and wake-acknowledgement wire formats, whose generator harness [`tests/lib.sh`](../tests/lib.sh) owns, and one periodic, opt-in mutation probe that proves the safety-guard suites catch a weakened refusal: [`bin/fm-mutation-probe.sh`](../bin/fm-mutation-probe.sh), [`.github/workflows/mutation-probe.yml`](../.github/workflows/mutation-probe.yml), and its [last run](verification/safety-guard-mutation.md).
There are no fuzzing or formal checks.
The pipeline's agent-driven test step sits on the boundary with layer 5 because it spends tokens.

### 4. Runtime and observability

- Supervision wakes, stale detection, and heartbeats: the watcher and wake queue described in [architecture](architecture.md#event-driven-supervision).
- A ready PR that degrades, such as a failing check, wakes firstmate with the failure: [`bin/fm-pr-check.sh`](../bin/fm-pr-check.sh).
- Long-polling sources and registered checks become durable wakes: [`bin/fm-procevent.sh`](../bin/fm-procevent.sh) and [`bin/fm-check-register.sh`](../bin/fm-check-register.sh).
- Cost and health monitors: [`bin/fm-startup-growth-check.sh`](../bin/fm-startup-growth-check.sh) for startup surface growth, the [memory guard](jev-guards.md), the [usage warner](usage-warner.md), and [`bin/fm-quota-choose.sh`](../bin/fm-quota-choose.sh) for quota-aware dispatch.
- CI lint telemetry and the behavior timing aggregate: [`.github/workflows/ci.yml`](../.github/workflows/ci.yml).
- An opt-in record of dispatch, status, PR-ready, merge, and cleanup events: the [fleet ledger](fleet-ledger.md).

These signals observe the fleet, not the trustworthiness of the loop itself; see the precondition above.

### 5. Prose and evals

- The always-loaded contract is `AGENTS.md`, capped in bytes by `alwaysLoadedByteBudgets` and checked by `bin/fm-doc-audience-check.sh`; [documentation audiences](documentation-audiences.md#always-loaded-byte-ceilings) owns the ceiling and its reason.
- Conditional detail lives in agent-only skills under `.agents/skills/`, loaded on a trigger stated in each description; `firstmate-coding-guidelines` owns placement, the one-owner rule, and trigger hygiene.
- Startup memory files have their own token budget, owned by [configuration](configuration.md#startup-memory-budget-configstartup-memory-budget), and their growth is watched by `bin/fm-startup-growth-check.sh`.
- Validation-pipeline agents skip project prose through `disable_project_settings` in `.no-mistakes.yaml`, so review, fix, and test agents do not pay the supervisor contract.
- Review rules for the external reviewer: [`.greptile/rules.md`](../.greptile/rules.md).
- An opt-in eval runs the `harness-adapters` routing skill against scenarios and scores the plan by exact match: [`tests/fm-harness-adapter-instructions-live-e2e.test.sh`](../tests/fm-harness-adapter-instructions-live-e2e.test.sh).
- An opt-in eval sends `AGENTS.md` with scenarios for three costly rules (captain-facing translation, ask-user authority, scout or ship) to any model command and scores the replies deterministically, outside default CI: [`tests/fm-always-loaded-rule-eval-live.test.sh`](../tests/fm-always-loaded-rule-eval-live.test.sh), with dated results, re-run on every model change, in [always-loaded rule evals](verification/always-loaded-rule-evals.md).

Skill descriptions are always loaded but have no byte ceiling, and the remaining always-loaded rules are not proven by an eval.

### 6. Human review

- Merge authority, the `+yolo` relaxation, and the refusal to merge red or unreported PRs: `AGENTS.md` section 7, enforced by `bin/fm-pr-merge.sh` and `bin/fm-merge-local.sh`.
- The pipeline owns automated review, so no extra manual review is stacked on it: `AGENTS.md` section 7.
- Ambiguous or scope-changing review findings escalate to the captain, and the implementing worker never answers its own: the [`ask-user-authority`](../.agents/skills/ask-user-authority/SKILL.md) and [`validation-supervision`](../.agents/skills/validation-supervision/SKILL.md) skills.
- Outside pull requests run the full suite only after a maintainer adds the `full-ci` label: [`CONTRIBUTING.md`](../CONTRIBUTING.md#the-full-ci-label).
- Destructive, irreversible, and security-sensitive actions always escalate: `AGENTS.md` sections 1 and 7.

## Adding or moving a check

Place a new check on the highest layer the push-upward rule allows, state its contract in its owner, and add one line here naming the check and that owner.
When a check moves up a layer, move its line here and reduce the old prose rule to a pointer or remove it.
