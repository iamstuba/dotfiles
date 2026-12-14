# dotfiles

## Agent skills

### Issue tracker

Issues live as local markdown files under `.scratch/`. See `docs/agents/issue-tracker.md`.

`.scratch/` is its own git repo, a clone of the private `dotfiles-scratch`, and
this repo ignores it. This overrides the global rule that `.scratch/` is never
committed: commit and push issue and spec changes there with `git -C .scratch`.
Never force-add them here.

### Branches

Work on `main` in this checkout, then commit and push. This overrides the
global rule that a change to repo files goes in a worktree.

### Triage labels

Default vocabulary: needs-triage, needs-info, ready-for-agent, ready-for-human, wontfix. See `docs/agents/triage-labels.md`.

### Public history

Nothing tracked here names a ticket: not a commit message, not a code comment,
not command output. Name the decision, not its number. Naming the tracker as a
mechanism, the way the sections here do, is fine.

No tracked file and no `.scratch/` note holds an email address, a username
or a work group or project name. Write `<work email>`, `<personal email>` or
`<user>`, and grep each change for them before committing. Pasted output in
the chat needs no redaction.

Nothing tracked says how the work Mac is run either. Name the apps it uses,
such as Chrome. A tracked file may name a tool that manages the Mac, such as
Workbrew, where the file has to work with it. It never says how that tool is
configured, what it reports, or what else watches the Mac.

### Domain docs

Single-context: one `CONTEXT.md` at the repo root and no ADRs. Decisions live in the `.scratch/` tickets. See `docs/agents/domain.md`.
