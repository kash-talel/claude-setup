# Project rules for the /issue agents (claude-setup)

The `issue-worker` and `pr-reviewer` agents read this file first. It adds to the kit's rules and
never relaxes them.

## Two copies of the kit
- `kit/`, `templates/` and `sync.ps1` are the source. Fix issues there.
- `.claude/scripts`, `.claude/agents`, `.claude/skills/issue`, `.claude/commands` and
  `.claude/kit.lock` are the installed copy that is running you. Never edit them in an issue PR,
  and never run `sync.ps1` on this repository. The owner updates them in a separate PR.
- So a fix in `kit/` does not change your own run. Test it through `tests/`.

## Testing
- `tests/run.ps1` runs every `tests/*.tests.ps1` under Windows PowerShell 5.1. Not `pwsh`.
- A bug fix needs a test that fails without the fix. Say in the PR that you saw it fail.
- Test scripts against a fake `gh` and throwaway repos, as `tests/merge-pr.tests.ps1` and
  `tests/sync.tests.ps1` do. Never test by merging, labelling or commenting on a real PR or issue,
  and never sync into the owner's real projects.
- A change to `kit/agents/pr-reviewer.md` needs an ACCEPT from `evals/reviewer/run.py` (README,
  "Changing a prompt"). It uses the owner's Claude usage: do not run it yourself, ask for it in the PR.
- Never delete or weaken a test to make a change pass.

## Who merges
The merge gate, the reviewer, the agents' instructions, CI and their tests are owner-only
(`review.ownerOnlyPrefixes`): agents prepare and review those PRs, the owner merges them. Keep a PR
that needs none of those files free of them, so it does not have to wait. Only the owner adds the
`approved` label.

## Pre-approved
None.

## Specs
None. The header comment of each script and `README.md` describe the intended behaviour; update
them in the same PR when it changes.

## Skills
None.

## Labels
No domain labels. Label anything that touches merging, review, permissions or secrets
`review-required`.

## Environment
Plain `powershell -NoProfile -File ...`. There is no build and no app to launch.

## Review checklist
- **Fails closed**: a `gh` or `git` error, empty output or unexpected JSON must never lead to a
  merge, a skipped review or a deleted worktree.
- **PowerShell 5.1**: JSON arrays from `gh` go through `ConvertFrom-GhJson`; native stderr under
  `Stop` is a terminating error; scripts have no BOM, so keep them ASCII.
- **Generic**: nothing in `kit/` names one project. Project details belong in `project.json`.
- **Weaker gate**: any change that lets something merge with less checking than before is
  escalated to the owner, even if the issue asks for it.
- **Existing projects**: older `project.json` and `kit.lock` files still work.
