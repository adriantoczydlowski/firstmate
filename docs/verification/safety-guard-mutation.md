# Safety guard mutation probe

Audience: maintainer verification.

This record holds the latest run of `bin/fm-mutation-probe.sh`, which weakens one safety-guard refusal at a time and confirms a behavior suite fails.
The script header owns the mutant catalog, the verdicts, and the options.
The probe is periodic, not a per-pull-request check: run it by hand, or from `.github/workflows/mutation-probe.yml`, whose weekly schedule runs only where the repository variable `FM_MUTATION_PROBE` is `1`.
Refresh this record after changing a probed guard, its suite, or the catalog.

## What a kill proves

Each mutant replaces one guard condition so the refusal never fires.
A kill means a named suite passed on the unmutated copy and then failed against the mutant, so that suite would catch the same regression in a real change.
A surviving mutant names a guard whose refusal no listed suite exercises.
Disabling `validate_spawn_worktree` survives `tests/fm-tangle-guard.test.sh` and `tests/fm-spawn-worktree-settle.test.sh`, because the tmux spawn path screens the worktree before that check and only the Orca, leased, and relaunch paths reach it.
The catalog therefore names `tests/fm-backend-orca.test.sh` for that mutant, and that suite kills it.

## Run 2026-12-13

Commit `27314c5edf0ea2be5b324ef739b2056270c90c74`, clean tree.
Host: Linux 6.18.58.1-microsoft-standard-WSL2 x86_64 under WSL2, GNU bash 5.3.9, git 2.53.0, tmux 3.6, tasks-axi 0.2.6.
The host was shared with other work, so durations are several times the CI hints and are not a performance measurement.
The nine mutants ran as three concurrent invocations, each with its own scratch clone:

```bash
bin/fm-mutation-probe.sh --timeout-secs 7200 --mutant teardown-dirty-refusal --mutant teardown-unlanded-refusal
bin/fm-mutation-probe.sh --timeout-secs 7200 --mutant pr-merge-red-check --mutant pr-merge-draft --mutant pr-merge-unreported-required
bin/fm-mutation-probe.sh --timeout-secs 7200 --mutant spawn-primary-checkout --mutant spawn-isolation-assert --mutant send-fm-home-required --mutant send-dead-explicit-target
```

Output, each exiting 0:

```text
fm-mutation-probe: commit=27314c5edf0ea2be5b324ef739b2056270c90c74 tree=clean mutants=2 started=2026-12-13T12:52:49Z
baseline tests/fm-teardown.test.sh pass duration_ms=1099851
mutant teardown-dirty-refusal killed suite=tests/fm-teardown.test.sh exit=1 duration_ms=8460
mutant teardown-unlanded-refusal killed suite=tests/fm-teardown.test.sh exit=1 duration_ms=19813
summary mutants=2 killed=2 survived=0 stale=0 invalid=0 unproven=0 finished=2026-12-13T13:11:38Z

fm-mutation-probe: commit=27314c5edf0ea2be5b324ef739b2056270c90c74 tree=clean mutants=3 started=2026-12-13T12:52:49Z
baseline tests/fm-pr-merge.test.sh pass duration_ms=1678957
mutant pr-merge-red-check killed suite=tests/fm-pr-merge.test.sh exit=1 duration_ms=140409
mutant pr-merge-draft killed suite=tests/fm-pr-merge.test.sh exit=1 duration_ms=10005
mutant pr-merge-unreported-required killed suite=tests/fm-pr-merge.test.sh exit=1 duration_ms=1137036
summary mutants=3 killed=3 survived=0 stale=0 invalid=0 unproven=0 finished=2026-12-13T13:42:16Z

fm-mutation-probe: commit=27314c5edf0ea2be5b324ef739b2056270c90c74 tree=clean mutants=4 started=2026-12-13T12:52:49Z
baseline tests/fm-spawn-worktree-settle.test.sh pass duration_ms=23010
baseline tests/fm-tangle-guard.test.sh pass duration_ms=123530
baseline tests/fm-backend-orca.test.sh pass duration_ms=125894
baseline tests/fm-spawn-pool-base-freshen.test.sh pass duration_ms=297655
baseline tests/fm-send-strict.test.sh pass duration_ms=28779
mutant spawn-primary-checkout killed suite=tests/fm-spawn-worktree-settle.test.sh exit=1 duration_ms=15846
mutant spawn-isolation-assert killed suite=tests/fm-backend-orca.test.sh exit=1 duration_ms=69447
mutant send-fm-home-required killed suite=tests/fm-send-strict.test.sh exit=1 duration_ms=6737
mutant send-dead-explicit-target killed suite=tests/fm-send-strict.test.sh exit=1 duration_ms=11208
summary mutants=4 killed=4 survived=0 stale=0 invalid=0 unproven=0 finished=2026-12-13T13:04:33Z
```

All nine mutants were killed.
