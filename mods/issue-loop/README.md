# issue-loop

`/issue-loop` works through the open issues of a project that has the claude-setup kit. Each round is
`/issue`, then, if the banner says APPROVED, NOT MERGED, a merge through `merge-pr.ps1 -Reviewed -Head <commit>`.

- `/issue-loop` runs until no issue is left; `/issue-loop 5` runs five; `/issue-loop stop` ends it after
  the current issue. Telling Claude to stop after this issue does the same. To stop an issue right now, stop its `issue-dispatcher` agent: that ends the loop too.
- `/issue` works in the background, so you can keep talking to Claude, and Esc only interrupts your own
  conversation. The loop never clears it, but `/clear` by you ends the loop.
- It starts `/issue` only when no other `/issue` is running, also one from before `/clear`: beside one,
  `/issue` would run in the foreground. Until then it shows "waiting for an earlier /issue to end".
- If a run stops early, the loop waits until its worker has ended too, then ends and names the issue and
  the command that picks it up again.
- PRs that need the owner's decision, may only be merged by the owner, or hold unpushed work are never
  merged. They are listed at the end.
- It ends by itself after 3 unfinished issues in a row, a setup problem, or an API or usage-limit error.
- Restarting Claude ends the loop.
