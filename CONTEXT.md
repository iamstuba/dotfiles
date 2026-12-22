# Dotfiles

Configuration and setup for a replacement work Mac and routine updates.

## Language

**Mac**:
The work Mac this repo bootstraps. Identity, secrets and local paths stay outside tracked files.
_Avoid_: laptop, host, machine, personal machine

**Manifest**:
The three tracked files that declare the setup. See [Layout](README.md#layout) for the split. Global tasks find the clone through `DOTFILES` or its default because `{{ config_root }}` in the linked file does not name the clone.
_Avoid_: package list

**Brewfile**:
The tracked list of Homebrew formulae, casks and taps. The `pre-packages` hook runs `bin/brew-packages` to install missing packages.
_Avoid_: bundle, package list

**Trust**:
The installer marks both mise files trusted before bootstrap. Each disposable home needs its own trust.
_Avoid_: allow, approve, whitelist

**Tap package**:
A Homebrew formula or cask that lives in a third-party tap rather than homebrew-core or homebrew-cask. A Brewfile names it with its tap.
_Avoid_: brew fallback, source build, third-party formula

**Workbrew's brew**:
`/opt/workbrew/bin/brew`. The installer and `bin/brew-packages` prefer it to Homebrew's `brew` when present.
_Avoid_: the wrapper, managed brew

**Bootstrap**:
One run of the manifest that takes a fresh Mac to fully configured. Rerunnable.
_Avoid_: install, provision, setup

**Installer**:
The one-line `bash -c "$(curl ...)"` script that takes a fresh Mac through bootstrap. Two phases: attended, then unattended.
_Avoid_: setup script, curl-pipe-bash

**Attended phase**:
The part of the installer that can ask for terminal input. It obtains sudo approval, finishes the Command Line Tools install and runs `bin/setup-git` in the clone. This includes any GitHub permission retry.
_Avoid_: interactive part

**Unattended phase**:
The installer closes terminal input, trusts the manifest, exports certificates on the work Mac and runs bootstrap. A failed Brewfile install stops bootstrap. App dialogs can wait. The private tracker clone runs in batch mode after bootstrap links the SSH config.
_Avoid_: automatic part

**Hook**:
A shell command mise runs at a fixed point of bootstrap. The three hooks are `pre-packages`, `post-defaults` and `final`. The global `postinstall` hook runs after tool installs, even outside bootstrap.
_Avoid_: script, step, phase

**Task**:
A mise task, run on demand or from bootstrap, with the manifest's tools on PATH. Anything that needs `bat`, `jq` or `herdr` is a task, never a hook.
_Avoid_: script, job, command

**Manual step**:
An action in the README that no tracked file can perform, done once after the restart.
_Avoid_: click, todo, post-install

**Local file**:
An untracked file that holds settings or identity for this Mac.
_Avoid_: override, secrets file

**Profile**:
A directory tree paired with the git identity and signing key used inside it, in place of the Mac's default identity. Each profile is its own local file, included by path.
_Avoid_: work config, includeIf

**Workspace**:
An AeroSpace virtual desktop, addressed by a key and holding one or two windows.
_Avoid_: space, desktop, screen

**Input source**:
The macOS keyboard layout every Mac types with. Stock Finnish, picked in Setup Assistant. Left Option types characters and right Option is the terminal's Alt.
_Avoid_: keyboard layout, keymap

**Base**:
The upstream Neovim starting config copied into the repo once and owned from then on. Never pulled again.
_Avoid_: distro, distribution, framework

**Git TUI**:
The full-screen git client used for staging, branching and history. lazygit. Not where diffs get read for review.
_Avoid_: TUI, porcelain, git client

**Review TUI**:
The full-screen client for reading a diff or a pull request. tuicr. Owns no git state.
_Avoid_: TUI, diff viewer, code review tool

**Coding agent**:
Claude Code or Cursor CLI. Both run in herdr panes.
_Avoid_: assistant, AI, bot, LLM

**Cursor CLI**:
The `cursor-agent` command from the `cursor-cli` cask, run in herdr panes on the work Mac. Not the Cursor IDE app, and not Grok Build's `grok` CLI.
_Avoid_: Cursor, Grok Build, agent CLI

**Skill export**:
A folder the pinned plugin manifest lists under `skills`. `mise run setup-cursor-skills` links the folder with its helpers. A `SKILL.md` elsewhere in the checkout does not make its folder an export.

**Shared instruction file**:
`home/.agents/AGENTS.md`, the one file every coding agent on a Mac reads as its global instructions, linked to a different path in each. Half the owner's own rules, half a vendored copy of someone else's writing rules.
_Avoid_: CLAUDE.md, rules file, system prompt

**Shared settings**:
`mise run setup-claude` validates `home/.claude/settings.shared.json` and `home/.claude/settings.work.json` before merging both into `~/.claude/settings.json`. Then `mise run setup-cursor` checks that the merged denies include both fragments. It adds applicable user and managed denies to `~/.config/cursor/cli-config.json`. Claude Code keeps its asks. Both files stay untracked and keep local permissions.
_Avoid_: settings template, base settings, tracked settings

**Status line**:
`home/.claude/statusline.sh`, which Claude Code runs after each message. It prints the model, the effort level and the tokens in context against the window. Inside herdr it reports the context percentage as a pane token that herdr's agent sidebar shows beside each Claude session. While idle compaction applies, both show the clock time it runs at. The sidebar also shows the session's estimated cost. The account's rate limits go to a state file instead. `home/.claude/usage.sh` reports them once, under herdr's first space in the sidebar, with the account's monthly usage credits, which it fetches from the endpoint `/usage` calls, only after a session has been active since the last fetch.
_Avoid_: status bar, bottom bar, footer

**Agent multiplexer**:
The terminal layer that owns the panes coding agents run in and reports whether each is working, idle or blocked. Blocked means the agent waits on the user, such as at a permission prompt. herdr, on every Mac. Does not queue work or restart agents.
_Avoid_: orchestrator, harness, agent manager

**Bar**:
The strip at the top of every display that replaces the hidden macOS menu bar. Shows workspaces, AeroSpace's mode, review requests and machine readouts. SketchyBar.
_Avoid_: menu bar, status bar, top bar

**Theme**:
The one colour scheme and font pair every tracked config uses. Tokyo Night Night, dark only, Monaspace Neon. No switching.
_Avoid_: colorscheme, palette, theme pack

**Area**:
The unit implementation runs in, one at a time: the files one spec implements, from the tickets that own them.
_Avoid_: feature, epic, milestone

**Rehearsal**:
`mise bootstrap --dry-run` on a Mac before its first real bootstrap. Prints hook bodies without running them, so everything the pre-packages hook installs and the post-defaults hooks go untried by the rehearsal itself.
_Avoid_: trial, test run

**Smoke test**:
`tests/smoke.sh`, what `mise run check` runs. It checks the manifest and tracked configs. The installer, `setup-git`, agent setup and updates run in disposable homes with stubs for external commands. Connector checks are live checks. Each area extends the same file.
_Avoid_: CI, test suite

**Probe**:
One named section of the smoke test, passing or failing on its own line. Asks the tool it covers wherever it can, because a config file containing the right line proves only that someone wrote the line.
_Avoid_: block, assertion, case

**Live check**:
A check run by hand on a real Mac against real services, once or again after a change, its result recorded in the issue that ran it. Never part of the smoke test.
_Avoid_: probe, one-off test, manual test

**Model check**:
The live check that confirms the shared instruction file, the rules and the skills load and get followed under each model the owner runs in Cursor CLI. Its parts are tasks, not probes.
_Avoid_: per-model probe, eval

**Launcher**:
The field on Cmd+Space that opens apps, pastes from clipboard history and answers sums. Vorssaint's Command Bar.
_Avoid_: Spotlight, Raycast, search bar

**Work browser**:
Chrome. It holds the work session and the work password manager.
_Avoid_: second browser, devtools browser, Chromium, Helium
