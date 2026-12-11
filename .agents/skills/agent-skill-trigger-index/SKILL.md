---
name: agent-skill-trigger-index
description: Load only when auditing or maintaining the complete skill trigger index.
user-invocable: false
metadata:
  internal: true
---

# Skill trigger index

Every skill's description is its load trigger, and the harness lists those descriptions in every session.
The list below is generated from them by `bin/fm-skill-check.sh --write-index`; edit a skill's own description, never this list, and regenerate.
`bin/fm-skill-check.sh` fails when this list is stale, when a skill lacks its required metadata or a trigger-phrased description, and when the joined descriptions exceed their byte ceiling; its header owns those rules.

<!-- BEGIN GENERATED SKILL INDEX: bin/fm-skill-check.sh --write-index -->

## Captain-invocable skills

- `afk` - Enter the away posture when the captain invokes /afk, says they are going afk, `state/.afk-contract` or `state/.afk` exists, an incoming message starts with `FM_INJECT_MARK`, or any `state/.subsuper-*` marker is involved.
  Load it at once in the /afk turn, before any other work, and on the first unmarked message while away to render the return brief.
- `ahoy` - Recap visible session events and guide the captain through visibly unanswered decisions when the captain explicitly invokes /ahoy, with a Bearings fallback when /ahoy is the session's first real captain message.
- `bearings` - Generate a "pick up where I left off" fleet digest.
  Use when the captain invokes /bearings (plain, file, or lavish) or asks for a bearings report, morning brief, status report, catch-up, "where did I leave off", or "what's in the works".
  Also use on a contributions check wake, when filing work linked to an upstream issue, and on a procevent lavish wake whose source id is the bearings board's.
- `lavish-url` - Capture a web page URL into an armed, annotatable Lavish review snapshot and route its feedback to the owning project's backlog.
  Use when the captain invokes /lavish-url <url> [--mobile] or asks to review, annotate, or mark up a live or local website page in Lavish.
  Also use on a procevent lavish wake whose source id `bin/fm-lavish-url.sh owns` accepts.
- `quiet` - Enter quiet supervision mode when the captain invokes /quiet or asks for quiet mode, quiet-while-present, or fewer routine wake turns while they stay in the session.
  Unlike /afk, ordinary captain chat does not exit it; only an explicit `/quiet off` does.
- `stow` - Sweep the session for uncaptured durable knowledge and unfiled or wrong open work records, and curate startup memory.
  Use when the captain invokes /stow (e.g. "/stow", "stow what you've learned"), before a session reset or context compaction, or periodically to keep operational memory current.
- `updatefirstmate` - Self-update a running firstmate and its secondmates to the latest from origin, or from a configured self-update source.
  Use when the captain invokes /updatefirstmate (e.g. "/updatefirstmate", "update firstmate", "pull the latest firstmate").

## Agent-only skills

- `agent-skill-trigger-index` - Load only when auditing or maintaining the complete skill trigger index.
- `ask-user-authority` - Single owner of ask-user finding policy.
  Load before deciding any ask-user finding.
- `away-quiet-supervision` - Load whenever /afk or /quiet is invoked, an away or quiet record exists, or a marked away-supervisor message arrives.
- `bootstrap-diagnostics` - Load when the session-start digest's bootstrap or network-checks section, or a standalone bin/fm-bootstrap.sh or bin/fm-startup-network.sh run, prints an actionable diagnostic line - MISSING, MISSING_MANUAL, OUTDATED, PRESENTATION_UNAVAILABLE, BROWSER_UNAVAILABLE, BROWSER_PROBE_CLEANUP, BACKEND_INVALID, NEEDS_GH_AUTH, TANGLE, STARTUP_MEMORY_BUDGET, CREW_DISPATCH invalid, FLEET_SYNC, NETWORK_CHECKS, HOME_SUMMARY, BACKLOG_RECONCILE, SECONDMATE_SYNC, SECONDMATE_LIVENESS, SECONDMATE_HANDOFF, NUDGE_SECONDMATES, RECORD_HYGIENE, or FMX - or reports that an interrupted backlog cleanup may have left an endpoint or local copy.
  A silent bootstrap section, or any other BOOTSTRAP_INFO fact, means no skill load.
- `captain-facing-translation` - Agent-only label-to-plain-English mapping for captain-facing messages.
  Load before sending the captain a message whose evidence carries an internal Firstmate label, such as a worktree, wake, hold, gate, status prefix, pipeline state, harness or backend name, or fail-closed wording, so it is rewritten into the captain's nouns.
- `captain-hold-lifecycle` - Load before treating an investigation, scout report, structured review, or Lavish review as complete, before ending a visual review that exposed a captain decision, when recording or routing the captain's answer, and on any RECORD DIVERGENCE line the wake drain prints.
- `diagnostic-reasoning` - Load before scoping a reported bug and before acting on a diagnostic report.
- `firstmate-codexapp` - Load before creating, reading, steering, archiving, debugging, or reviewing a Codex App visible thread for Firstmate work, and before responding to requests to make Codex App native to Firstmate.
- `firstmate-coding-guidelines` - Load before editing firstmate's shared, tracked material as defined by AGENTS.md section 1, whether working as firstmate directly or as a crewmate briefed on a firstmate-repo task.
- `firstmate-orca` - Load when switching to Orca, spawning or supervising Orca-backed work, smoke-testing Orca backend behavior, debugging Orca task state, or reconciling Orca-backed task metadata.
- `firstmate-self-repo` - Load before dispatching, promoting, relaunching, or delivering any task whose project is the firstmate repository itself, when a firstmate bug or improvement idea surfaces in ordinary use, before granting or revoking upstream publication authority, and before deciding whether any push, pull request, issue, comment, or fork may reach firstmate's own upstream.
- `fmx-respond` - Relay playbook, loaded only when Relay is enabled.
  Load on an "x-mention <request_id>", "x-mode-error ...", or "public-followup ..." check wake, on milestone and terminal wakes for a Relay-linked task before posting completion follow-ups, and whenever a promised final public reply must be created, reconciled, or delivered.
- `harness-adapters` - Load before spawning or recovering a crewmate or secondmate, handling a trust dialog, sending a harness-specific skill invocation, interrupting or exiting an agent, resuming an exited agent, or verifying a new harness adapter.
- `operational-home-layout` - Load when locating, interpreting, or changing Firstmate home, config, data, state, project, or generated runtime paths.
- `process-event-sources` - Load before arming a long-polling source firstmate owns, before registering a deterministic condition->action watch, on any `procevent <adapter> <source-id> <sequence>` check wake, and on any `process-event source stranded` or `process-event source failed to start` check wake.
- `project-management` - Load before adding, creating, removing, or initializing a project.
  Cloning or registering a project is add intake and uses the same trigger.
  Also load at each ship intake on a `no-mistakes-prod-only` project to classify the task's surface, and on a `no-mistakes` project whose registry adopted delivery tiers to predict the task's tier.
- `quota-array-dispatch` - Load when a crew-dispatch rule or default resolves to more than one profile candidate, or a Claude ship or scout is dispatched from a home that declares config/claude-accounts.
- `scout-completion` - Load when a scout reports completion, presents a visual artifact for iteration, or is being considered for promotion to implementation.
- `secondmate-provisioning` - Load when creating, seeding, validating, launching, recovering, handing backlog to, pushing inherited local material into, or retiring a secondmate home, or when editing data/secondmates.md.
- `session-start-recovery` - Load when the session-start digest reports unfinished checks, actionable diagnostics, recovery inputs, or output requiring interpretation.
- `ship-landing` - Load when a ship reports a PR or ready branch, when deciding or monitoring landing, and before task cleanup.
- `stuck-crewmate-recovery` - Load when the session-start digest reports an ordinary direct report's endpoint dead or its metadata has no window, after a stale wake, looping pane, repeated confusion, an answered-by-brief question, an unresponsive crewmate, or a failed steer, after observing a defeated Claude or Codex bypass, and when a live crewmate reports its no-mistakes pipeline dead, unreachable, or timed out.
- `validation-supervision` - Load when a ship starts or already has an active no-mistakes validation run, including a mid-run requirement change or finding, and before deciding or answering any ask-user finding.

<!-- END GENERATED SKILL INDEX -->
