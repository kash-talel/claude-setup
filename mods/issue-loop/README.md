# issue-loop

`/issue-loop` works through the open issues of a project that has the claude-setup kit. Each round is
`/clear`, `/issue`, then, if the banner says APPROVED, NOT MERGED, a merge through `merge-pr.ps1 -Reviewed`.

- `/issue-loop` runs until no issue is left; `/issue-loop 5` runs five; `/issue-loop stop` ends it after
  the current issue; Esc ends it now.
- PRs that need the owner's decision, or hold unpushed work, are never merged. They are listed at the end.
- It ends by itself after 3 unfinished issues in a row, a setup problem, or an API or usage-limit error.
- Restarting Claude ends the loop.
