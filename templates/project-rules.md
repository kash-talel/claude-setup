# Project rules for the /issue agents

The `issue-worker` and `pr-reviewer` agents read this file first. Keep each section short and
specific to this project. It can add rules; it never relaxes the kit's merge and review rules.

## Testing
How to test this project, and what agents must never do (for example: never drive the UI with
mouse or keyboard input; never touch the owner's real data; use a scratch data path).

## Pre-approved
Actions the owner has approved in advance for unattended agents (for example: closing or
reinstalling the installed app for an install test). Write "none" if there are none.

## Specs
Where the specs live (for example `docs/spec/`), and which spec files define data formats.

## Skills
Installed skills to use, and for which files.

## Labels
Domain labels for filed issues, beyond `bug`, `enhancement` and `severity:*`
(for example `crypto`, `protocol`).

## Environment
The command prefix for builds, app runs and app tests (for example
`. .claude/scripts/issue-env.ps1;`), and what it sets.

## Review checklist
Project-specific checks for the pr-reviewer, on top of the kit's checklist.
