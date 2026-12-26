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
- `templates/project.json`, `templates/project-rules.md`: starting points for a project's own files
- `sync.ps1`: installs/updates the kit in a project and writes `.claude/kit.lock`
- `tests/policy-decisions.ps1`: dumps every routing/merge/risk decision for a list of issues and
  paths, so the decisions of two Policy versions can be diffed

## Project config

`kit/scripts/Project.ps1` loads `.claude/project.json` and fails closed if it is missing.
`Policy.ps1` builds its label, title and path lists from it. The kit always adds a floor that a
project cannot remove: `.github/`, `.claude/`, `.agents/` and the agent instruction files stay
sensitive, and the review gate itself (including `.claude/project.json`) stays high-risk.

Prompt files (`hydrogen-*.md`, `ci-digest.md`) use `{{description}}`, `{{compatNotes}}` and
`{{ciSummary}}` from project.json. An unknown key stops the run.

## Status

| Part | State |
|---|---|
| Policy, Project loader, Guard, merge-pr, review-level, route-issue, issue-brief | ported |
| Hydrogen runner, brief, review, stats, CI digest | ported |
| `/issue` skill, routing command | ported |
| issue-next, issue-finish, agy-gate, policy-selfcheck, verify | ported (verify steps, self-check samples, dirty-ignore list from project.json) |
| issue-worker / pr-reviewer agents | ported; project details live in `.claude/project-rules.md` |
| issue-worktree (junctions, build slots) | ported; shared folders and slot from `worktree.*` |
| `sync.ps1` + `kit.lock` | done |
| `/issue-loop` mod | new; tests pass, not yet run on a real issue |

## Using it in a project

```powershell
powershell -NoProfile -File <kit>\sync.ps1 -Target <project>          # install / update
powershell -NoProfile -File <kit>\sync.ps1 -Target <project> -Check   # drift check, changes nothing
```

The first sync creates `.claude/project.json` and `.claude/project-rules.md` from `templates/`
when missing; fill them in. Sync never edits them afterwards. It refuses to overwrite a kit file
that was edited inside the project (fix it here instead, or pass `-Force`). Commit the result in
the project through its normal PR flow: `.claude/` is always reviewed.

Parity check (2026-11-29): with shush's rules in project.json, the kit Policy made the same
routing, merge and review-depth decisions as shush's own Policy for all 147 issues and every
tracked path. Only differences: reason text, and `.claude/project.json` is now high-risk.

## `/issue-loop` (optional)

Repeats `/clear` and `/issue` until no issue is left, and merges PRs the reviewer approved but left
open. `sync.ps1` does not install it: it is a Claude Code mod for your user account. Install or update
it from the kit folder, then restart Claude:

```powershell
$dst = "$env:USERPROFILE\.claude\skills\issue-loop"
New-Item -ItemType Directory -Force $dst | Out-Null
Copy-Item -Recurse -Force .\mods\issue-loop\* $dst
```

Test it with `claude plugin test mods/issue-loop`. Usage and stop rules: `mods/issue-loop/README.md`.
