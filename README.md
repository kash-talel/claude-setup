# claude-setup

Reusable Claude Code workflow kit: `/issue` routing, merge gate, `issue-worker` / `pr-reviewer`
agents, and the Gemini Hydrogen first-pass review and CI digests.

Generic only. Each project keeps its own rules in `.claude/project.json`, its CLAUDE.md and its
stack skills. Nothing project-specific belongs in this repo.

## Layout

- `kit/scripts/`: goes to `<project>/.claude/scripts/`
- `kit/agents/`, `kit/skills/issue/`, `kit/commands/`: go to `<project>/.claude/agents/`,
  `.claude/skills/issue/` and `.claude/commands/`
- `mods/issue-loop/`: the `/issue-loop` command, installed once per user, not per project (see below)
- `templates/project.json`, `templates/project-rules.md`, `templates/settings.json`: starting points for a project's own files
- `sync.ps1`: installs/updates the kit in a project and writes `.claude/kit.lock`
- `tests/run.ps1`: runs every `tests/*.tests.ps1` under Windows PowerShell 5.1; CI runs the same command,
  then `claude plugin test mods/issue-loop`
- `tools/audit-logs.py`: where agent time and tokens go, per project, from your local Claude logs
- `evals/reviewer/`: before/after test of the `pr-reviewer` prompt (see "Changing a prompt")
- `tests/policy-decisions.ps1`: dumps every routing/merge/risk decision for a list of issues and
  paths, so the decisions of two Policy versions can be diffed

## Project config

`kit/scripts/Project.ps1` loads `.claude/project.json` and fails closed if it is missing.
`Policy.ps1` builds its label, title and path lists from it. The kit always adds a floor that a
project cannot remove: `.github/`, `.claude/`, `.agents/` and the agent instruction files stay
sensitive, and the review gate itself (including `.claude/project.json`) stays high-risk.

Optional `finish.tryCommand` is the command `/issue` prints as "Try it" after a merge or an open
owner decision, with `{ref}` replaced by `origin/main` or the PR branch, for example
`"powershell -NoProfile -File scripts/try.ps1 -Ref {ref}"`. Nothing is printed when it is not set.

Two optional keys keep the owner in charge of unattended runs:
- `issues.requireLabel` (e.g. `"approved"`): `/issue` only picks issues with this label. Naming an
  issue (`/issue 12`) still runs it. Agents are told never to add the label.
- `review.ownerOnlyPrefixes`: `merge-pr.ps1` refuses to merge a PR touching these paths, even after
  the pr-reviewer approved it, and labels it `needs-review`. The owner merges it on GitHub.
  Once any path is listed, `.claude/` and `.github/` are included.

The `issue-worker` and `pr-reviewer` agents get only the tools on the `tools:` line of their file,
so they have no MCP connector tools themselves. This is not a sandbox: `pr-reviewer` has `Agent` for
`/code-review`, and an agent it starts gets its own tools. So a hook in `.claude/settings.json`
(`block-connectors.ps1`) refuses every connector call made inside a subagent of the project, at any
depth, including subagents you start yourself. Your own conversation keeps them. A project that needs more (say a browser MCP server for UI
tests) lists them in project.json, then runs `sync.ps1` again:
`"agents": { "extraTools": ["mcp__playwright__*"] }`. Both agents get them, and the hook lets them through. An entry is a built-in
tool name, `mcp__<server>`, `mcp__<server>__*` or `mcp__<server>__<tool>`; anything else stops the sync.

When the Gemini first pass gives no result (quota used up, timeout, error), `merge-pr.ps1` merges a
routine PR on CI alone by default. `"review": { "firstPassUnavailable": "review" }` sends such a PR to
the pr-reviewer instead. While the quota is used up, the `/issue` banner says until when.

Prompt files (`hydrogen-*.md`, `ci-digest.md`) use `{{description}}`, `{{specPaths}}`,
`{{compatNotes}}` and `{{ciSummary}}` from project.json. An unknown key stops the run.
`specPaths` says where the project's specs are (e.g. `"docs/spec/, docs/FORMAT.md"`); without it
the models are pointed at the specs named in `.claude/project-rules.md` ("Specs") or CLAUDE.md.

A `verify.steps` entry with `"parallel": true` starts first and runs beside the others. Use it for a
check that shares no files or locks with them, such as a type check beside cargo; two cargo builds
only wait for each other.

## Changing a prompt

A prompt that reads better can work worse, and the kit sends it to every project. So measure it:

1. Look for the problem in the logs: `python tools/audit-logs.py --days 30 [--project nerd]`. Claude
   Code deletes logs after 30 days; set `"cleanupPeriodDays": 365` in `~/.claude/settings.json`.
2. Change the prompt, then compare it with the old one:
   `python evals/reviewer/run.py --before origin/main` (`--after` defaults to your working copy).
   Ten small PRs, eight with a planted bug, three times each per version. It uses your Claude usage;
   try `--reps 1 --case nonce` first. It prints ACCEPT, REJECT or UNDECIDED with the reasons; the
   rule is `decide` in `run.py`. Do not change the rule or the cases to make a prompt pass.
3. Four cases are `held_out`. Do not read their results while tuning, only at the end.
4. After the merge, sync one project, run about five issues, compare the audit, then sync the rest.

It tests the reviewer's instructions. `/code-review`, `gh` and the merge are stand-ins, so it does not say
how good `/code-review` is. `issue-worker` has no such test yet.

## `/issue` in the background

`/issue` runs as a subagent (`issue-dispatcher`) on Haiku. The conversation you type it in stays free
and keeps its own model, so you can go on talking to Opus while an issue is worked on; the banner
arrives there when the run ends. Each run starts with a fresh context, so no `/clear` is needed.

- The dispatcher waits for its worker and reviewer through a file (`issue-report.ps1`): the agent saves
  its report, the dispatcher keeps asking for it. In an interactive session agents always start in the
  background, and Claude Code ends a dispatcher that stops to wait, so do not go back to waiting for
  notifications. Headless `claude -p` does not show this: test changes here in a real terminal.
- Two runs never take the same issue: each claims its issue until it finishes or its Claude session
  ends. If you stopped a run by hand, `/issue 12 force` takes the issue over.
- The dispatcher adds a nesting level, and `/code-review` needs a fourth for its own agents. Claude's
  default limit is 3, so `.claude/settings.json` sets `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH` to 4. `/issue`
  stops with a setup message when it is lower. Restart Claude after changing it.
- `sync.ps1` creates `.claude/settings.json` from `templates/` when the project has none. It never edits
  an existing one: it lists what is missing, and `-Check` exits 2 until you add it.

## Status

| Part | State |
|---|---|
| Policy, Project loader, Guard, merge-pr, review-level, route-issue, issue-brief | ported |
| Hydrogen runner, brief, review, stats, CI digest | ported |
| `/issue` skill, routing command | ported |
| issue-next, issue-finish, agy-gate, policy-selfcheck, verify | ported (verify steps, self-check samples, dirty-ignore list from project.json) |
| issue-dispatcher / issue-worker / pr-reviewer agents | ported; project details live in `.claude/project-rules.md` |
| issue-worktree (junctions, build slots) | ported; shared folders and slot from `worktree.*` |
| `sync.ps1` + `kit.lock` | done |
| `/issue-loop` mod | runs on real issues; needs the kit with `issue-report.ps1` to get past the first one |

## Using it in a project

```powershell
powershell -NoProfile -File <kit>\sync.ps1 -Target <project>          # install / update
powershell -NoProfile -File <kit>\sync.ps1 -Target <project> -Check   # drift check, leaves the project alone
```

The first sync creates `.claude/project.json`, `.claude/project-rules.md` and `.claude/settings.json` from `templates/`
when missing; fill them in. Sync never edits them afterwards. It refuses to overwrite a kit file
that was edited inside the project (fix it here instead, or pass `-Force`). Commit the result in
the project through its normal PR flow: `.claude/` is always reviewed.

Sync also refuses to roll a project back: the commit in `kit.lock` must be an ancestor of the kit
checkout's `HEAD`. If it is not, update (or fetch) the kit checkout, or pass `-AllowDowngrade` to
install the older or diverged kit on purpose. `-Force` does not imply it. If the project was synced
from a kit branch that was squash-merged since, that commit never becomes part of `main`: with an
up-to-date kit, pass `-AllowDowngrade` once. Each run fetches the kit's `origin/main` and warns when
`HEAD` is behind it or the fetch fails. `-Check` shows the kit's `HEAD`, the locked commit and these
warnings.

## The kit on itself

This repo also runs the kit: `.claude/` is an installed copy, `kit/` is the source. `sync.ps1`
refuses to sync a checkout into itself, so update the copy from a second, up-to-date clone:
`powershell -NoProfile -File <other clone>\sync.ps1 -Target <this checkout>`. Do it in its own PR
after a kit fix has merged.

Parity check (2026-11-29): with shush's rules in project.json, the kit Policy made the same
routing, merge and review-depth decisions as shush's own Policy for all 147 issues and every
tracked path. Only differences: reason text, and `.claude/project.json` is now high-risk.

## `/issue-loop` (optional)

Repeats `/issue` in the background until no issue is left, and merges PRs the reviewer approved but left
open. `sync.ps1` does not install it: it is a Claude Code mod for your user account. Install or update
it from the kit folder, then restart Claude:

```powershell
$dst = "$env:USERPROFILE\.claude\skills\issue-loop"
New-Item -ItemType Directory -Force $dst | Out-Null
Copy-Item -Recurse -Force .\mods\issue-loop\* $dst
```

Test it with `claude plugin test mods/issue-loop`. Usage and stop rules: `mods/issue-loop/README.md`.
