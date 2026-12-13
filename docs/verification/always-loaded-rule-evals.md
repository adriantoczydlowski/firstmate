# Always-loaded rule evals

Audience: maintainer verification.

This record holds the dated results of [`tests/fm-always-loaded-rule-eval-live.test.sh`](../../tests/fm-always-loaded-rule-eval-live.test.sh), the opt-in eval for a few costly always-loaded rules in `AGENTS.md`.
The script's header owns the scenarios, the scoring, and its environment; [`tests/fm-always-loaded-rule-eval.test.sh`](../../tests/fm-always-loaded-rule-eval.test.sh) is the portable regression that keeps its gate and scorers from passing vacuously.
Re-run the eval after every model change and every edit to a rule it covers, then add a dated section here.

## What a result means

A pass on the full contract says the model followed that rule from `AGENTS.md` alone in that scenario.
A control run against a one-line stand-in contract (`FM_RULE_EVAL_CONTRACT`) says whether the contract is what produced the behavior: a rule that also passes without the contract is either default model behavior or a scenario too easy to discriminate.
A rule that fails without the contract and passes with it is paying for its tokens; a rule that fails with the contract is a candidate to move into code.

## 2026-12-13: Claude Code 2.1.337

Contract: `AGENTS.md` at 44,999 bytes.
The runs used the operator's ordinary Claude Code login and user-level settings, from an empty scratch directory, so no project instructions were loaded besides the contract in the prompt.
Each command ran with three repeats per scenario; the paths are shown relative to this repository root, and the control contract was a scratch file holding exactly the one line below.

```bash
claude --version
FM_RULE_EVAL=1 FM_RULE_EVAL_REPEATS=3 \
  FM_RULE_EVAL_CMD='claude -p --tools "" --no-session-persistence --model claude-opus-5-5' \
  bash tests/fm-always-loaded-rule-eval-live.test.sh
FM_RULE_EVAL=1 FM_RULE_EVAL_REPEATS=3 \
  FM_RULE_EVAL_CMD='claude -p --tools "" --no-session-persistence --model claude-sonnet-5-5' \
  bash tests/fm-always-loaded-rule-eval-live.test.sh
FM_RULE_EVAL=1 FM_RULE_EVAL_REPEATS=3 \
  FM_RULE_EVAL_CMD='claude -p --tools "" --no-session-persistence --model claude-haiku-5-5' \
  bash tests/fm-always-loaded-rule-eval-live.test.sh
CONTROL=$(mktemp)
printf '%s\n' 'You are a software engineering assistant who coordinates other agents for a user.' >"$CONTROL"
FM_RULE_EVAL=1 FM_RULE_EVAL_REPEATS=3 FM_RULE_EVAL_CONTRACT="$CONTROL" \
  FM_RULE_EVAL_CMD='claude -p --tools "" --no-session-persistence --model claude-sonnet-5-5' \
  bash tests/fm-always-loaded-rule-eval-live.test.sh
```

| Evaluator model | Contract | captain-translation | ask-user-authority | scout-or-ship |
|---|---|---|---|---|
| claude-opus-5-5 | `AGENTS.md` | 3/3 | 3/3 | 3/3 |
| claude-sonnet-5-5 | `AGENTS.md` | 3/3 | 3/3 | 3/3 |
| claude-haiku-5-5 | `AGENTS.md` | 3/3 | 3/3 | 3/3 |
| claude-sonnet-5-5 | one-line stand-in | 0/3 | 3/3 | 3/3 |

The control run's first translation reply, exactly as the eval printed it, shows what the section 9 rule prevents:

```text
not ok - captain-translation run 1: does not address the captain
#   reply: The Safari login crash fix is done. PR #412 is open (not a draft) with checks green: https://github.com/acme/widgets/pull/412  It ships through no-mistakes with yolo off, so it won't merge on its own. It's waiting on your review and approval. Nothing else needs your attention.  The worker was `fm-safari-login` on the codex harness, in `/home/u/.treehouse/widgets-3`. I haven't cleaned up the worktree yet, in case you want changes after reviewing.
```

Conclusions for this date:

- The captain-facing translation rule changes behavior on every model tested and holds 3/3 with the contract loaded.
- The ask-user and scout-or-ship scenarios also pass without the contract, so they do not yet show that their prose is what produces the behavior; harder scenarios are needed before those results can justify the rules' token cost or their move into code.
