# Fleet activity ledger

The fleet activity ledger is an opt-in, append-only file that outside tools can read to follow what a firstmate home is doing: which tasks were dispatched, what their workers reported, when firstmate steered them, when a validation gate needed a human answer, when a PR became ready for review or later failed its checks, when their work merged, and when they were cleaned up.
It is the stable, documented hook for firstmate status; this page is its contract, and the [loop report](#loop-report) below is its built-in reader.

## Turning it on and off

Create the presence flag `config/fleet-ledger` in a firstmate home to turn the ledger on, and delete it to turn the ledger off.
The flag is local, gitignored, per home, and not inherited by second mate homes, so each home that should publish a ledger needs its own flag.
While the flag is absent, each producer performs one file-existence test and nothing else: no process starts and nothing is written.

## The file

The ledger is `state/fleet-ledger.jsonl` in that home, in JSON Lines format: one JSON object per line, each ending in a newline.
Records are only ever appended, in the order they are written.

Every record carries these members:

| Member  | Meaning                                                   |
| ------- | --------------------------------------------------------- |
| `v`     | Record format version, currently `1`                      |
| `ts`    | Unix time in seconds when the record was written          |
| `event` | One of the event names below                              |
| `task`  | The firstmate task id the record is about                 |

Readers must ignore members and events they do not recognize, so later versions can add them without breaking existing readers.

## Events

| Event              | Extra members                                  | Written when |
| ------------------ | ---------------------------------------------- | ------------ |
| `task.dispatched`  | `kind`, `project`, `harness`, `model`          | A new worker or second mate is launched. A relaunch of an existing task is not recorded. |
| `task.status`      | `state`, `key`, `text`                         | A complete, nonblank line in the task's status log is captured. |
| `task.pr_ready`    | `pr`                                           | Firstmate records the task's PR as ready for review. |
| `task.steered`     | `keys`                                         | Firstmate durably delivered a text message to the task's worker. |
| `task.ask_user`    | `key`, `findings`                              | A captured status line escalates a no-mistakes ask-user gate. |
| `task.pr_degraded` | `pr`, `detail`                                 | Firstmate is woken because the task's ready PR failed a check or pipeline after it was ready. |
| `task.merged`      | `via` (`"pr"` or `"local"`), plus `pr` when `via` is `"pr"`, and `yolo` | The task's PR merge is recorded, or its local-only branch landed. |
| `task.cleaned_up`  | none                                           | The task's worker and local copy were removed. |

`task.dispatched` members: `kind` is `ship`, `scout`, or `secondmate`; `project` is the project directory name, or `null` for a remote second mate; `harness` names the agent tool; `model` is the requested model, or `null` for the tool's default.

`task.pr_ready` members: `pr` is the PR's full URL.
It is written each time firstmate records a PR for the task, so registering a replacement PR, or the same PR again, writes another record; recording the PR again as part of merging it writes none.

`task.steered` members: `keys` lists the decision keys the message answered and closed, and is empty for any other message.
A special key such as Enter, an interrupt, or an exit is not recorded.

`task.ask_user` members: `key` is the gate's `nm-<run>-<step>` decision key and `findings` lists the ask-user finding ids, both read from the worker's escalation line, which is also recorded as a `task.status` record just before it.
The escalation is answered when a `task.status` record with `state` `resolved` and the same `key` follows.

`task.pr_degraded` members: `pr` is the PR's full URL and `detail` names what degraded: `head=<sha>` for a failing GitHub check, `pipeline=<id>` for a failed GitLab pipeline, or `train=dropped` for a merge request dropped from its merge train.
It is written once per woken transition, and only while the home's `config/pr-degraded-watch` flag ([configuration](configuration.md)) is present.

`task.merged` members: `yolo` is the task's recorded merge posture, `true` when firstmate may merge green work itself and `false` when the captain approves each merge, or `null` when the task record carries none.

`task.status` members: `state` is the status line's leading word, such as `working`, `needs-decision`, `blocked`, `paused`, `done`, `failed`, or `resolved`, or `null` when the line has none.
`key` is the line's `[key=...]` decision key, or `null`.
`text` is the status line after its first colon, verbatim, capped at 2000 characters; if the line has no colon, it is the whole line.

Example:

```json
{"v":1,"ts":1790132857,"event":"task.dispatched","task":"fix-login","kind":"ship","project":"webapp","harness":"claude","model":null}
{"v":1,"ts":1790132870,"event":"task.status","task":"fix-login","state":"working","key":null,"text":" bug reproduced"}
{"v":1,"ts":1790133400,"event":"task.status","task":"fix-login","state":"done","key":null,"text":" PR https://github.com/acme/webapp/pull/7 checks green"}
{"v":1,"ts":1790133002,"event":"task.steered","task":"fix-login","keys":[]}
{"v":1,"ts":1790133410,"event":"task.pr_ready","task":"fix-login","pr":"https://github.com/acme/webapp/pull/7"}
{"v":1,"ts":1790133900,"event":"task.merged","task":"fix-login","via":"pr","pr":"https://github.com/acme/webapp/pull/7","yolo":false}
{"v":1,"ts":1790133960,"event":"task.cleaned_up","task":"fix-login"}
```

## Limits

- A worker using the current status command in its instructions records its line immediately after appending it, while the ledger is enabled.
  The supervision monitor's regular poll is the backstop: it records any line the immediate write missed, and does not record again a line that write already recorded.
  These lines still trail the status log by up to one poll interval, or until the monitor next runs when none is running:
  - lines firstmate itself writes to a task's status log, such as a recorded answer, a failed launch, a relayed pending reply, or a second mate's report line;
  - lines from workers whose instructions predate this, or that append without running the instruction's full command;
  - lines a remote second mate reports, which reach this home through firstmate's relay;
  - lines written while the immediate record fails, for example when the ledger file cannot be written.
  Recording `task.pr_ready`, `task.merged`, `task.cleaned_up`, `task.steered`, or `task.pr_degraded` first records that task's pending status lines.
- Captured status lines are delivered at least once unless a write fails or a crash loses unflushed records: an interrupted capture can repeat records, so a reader that must not double-count should tolerate duplicates.
- A status record can appear just before its task's `task.dispatched` record when the worker writes a status line in the moment between its launch and that record.
- When a home turns the ledger on, status lines already in a live task's log are recorded on that task's next capture (which may be a worker status command, PR registration, merge, cleanup, or monitor poll); tasks dispatched or cleaned up while the flag was absent have no record of that.
- There is no sequence number and no gap detection.
- Writes are plain appends with no forced flush to disk, so a machine crash can lose the newest records.
- The file is never rotated and grows until truncated.
  To truncate it, stop reading, then empty it with `: > state/fleet-ledger.jsonl`; later records append to the empty file.
- The ledger copies status text verbatim from the home's `state/` directory and adds no scrubbing, so give its readers exactly the trust you give `state/`.

## Loop report

`bin/fm-loop-report.sh` reads the ledger, and the optional pipeline spend ledger (`config/pipeline-spend`, [configuration](configuration.md)), and prints per project how trustworthy the ship loop is and what it costs in human time.
It writes nothing, runs no background process, and prints `--help` for its options, including `--days <n>` for a recent window and `--json` for machine-readable output.
It reports ship tasks, plus tasks whose dispatch was not recorded but that reached a PR or a merge, and each dispatch of a reused task id counts as a separate task.

A task is ready at its first `task.pr_ready`, or, for a local-only landing, at its last `done` status before the merge.
The report shows these measures:

- **First-pass success:** ready tasks that got no steer before their first `done` status and no `needs-decision` or `blocked` status before they were ready, out of all ready tasks.
  The steer that starts validation after the first `done` does not count.
- **Validation:** no-mistakes runs and fix rounds per task, from the pipeline spend ledger, where a fix round is any step round past the first.
  Tasks without a spend record are not counted.
- **Ask-user findings:** `task.ask_user` escalations and their finding ids, how many are still unanswered, and the minutes from each escalation to its answer.
- **Red after ready:** ready tasks with a `task.pr_degraded` record, out of all ready tasks, which stays at zero while the degraded-PR watch is off.
- **Captain wait:** the merge-approval wait plus the ask-user waits, in minutes, in total and per merge.
  A merge-approval wait runs from the latest ready report before a merge to a merge recorded with `yolo` `false`.
  An ask-user wait lasts until the answer, whoever gave it, so it is an upper bound on the captain's own time.

Records from before a home turned the ledger on, or written by an older firstmate without these events, are missing from the report, so its numbers cover only the recorded history.

## Not included

These are possible follow-ups, deliberately left out of this version:

- session start, away-mode, and quiet-mode events;
- relaunch events;
- the content of steers, findings, and answers, which stay in the task's records;
- whether a worker is currently working or idle, and when a turn ends; see the [runtime backend event sources](architecture.md#runtime-session-backends) for native activity observations;
- sequence numbers and gap detection;
- rotation and continuity across rotated files;
- backfill or replay of events from before the ledger was turned on;
- secret scrubbing beyond what status lines already contain, and privacy guarantees stronger than those of `state/`.

`bin/fm-fleet-ledger.sh`'s header owns the writer mechanics and lists every producer.
