# claude-setup

Reusable Claude Code workflow kit: `/issue` routing, merge gate, `issue-worker` / `pr-reviewer`
agents, and the Gemini Hydrogen first-pass review and CI digests.

Generic only. Each project keeps its own rules in `.claude/project.json`, its CLAUDE.md and its
stack skills. Nothing project-specific belongs in this repo.

## Layout

- `kit/scripts/`: goes to `<project>/.claude/scripts/`
- `kit/skills/issue/`, `kit/commands/`: go to `<project>/.claude/skills/issue/` and `.claude/commands/`
- `templates/project.json`: starting point for a project's `.claude/project.json`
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
| issue-worker / pr-reviewer agents (project-rules split) | to do |
| issue-worktree (junctions, build slots) | to do, last |
| sync script + `kit.lock` | to do |

Parity check (2026-11-29): with shush's rules in project.json, the kit Policy made the same
routing, merge and review-depth decisions as shush's own Policy for all 147 issues and every
tracked path. Only differences: reason text, and `.claude/project.json` is now high-risk.
