# dotfiles

Configuration and setup for my work Mac. Inspired by
[nicknisi/dotfiles](https://github.com/nicknisi/dotfiles).

## Bootstrap

1. In Setup Assistant: sign in to the Apple Account, decline Apple Intelligence, choose the Finnish keyboard and nothing else, skip Siri.
2. Open Terminal and run the line below. Stay until the installer announces the unattended phase. Finish the Command Line Tools install if prompted, then follow the Git login and SSH key prompts.

   ```sh
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/iamstuba/dotfiles/main/install.sh)"
   ```

3. Approve the AeroSpace, Karabiner-Elements and Vorssaint dialogs when you return.
4. Restart when the installer says it finished. If a step failed, fix the reported problem and run the retry command it printed.

## After the restart

System Settings

- In Apple Intelligence & Siri, verify Apple Intelligence is off.
- In Notifications, set [Show previews](https://support.apple.com/guide/mac-help/notifications-settings-mh40583/mac) to When Unlocked.
- Desktop & Dock: leave "Displays have separate Spaces" on. SketchyBar needs it.
- Keyboard: in Keyboard Shortcuts > Input Sources, untick both shortcuts. The first takes Ctrl+Space, which accepts a zsh suggestion.
- The native menu bar is hidden under the bar. For its icons and the Wi-Fi name, press Option+Shift+Ö, then B, and hover the top edge. The same two keys bring the bar back.

Vorssaint

- In the first-run picker, skip the ready setups and tick only these features: Command Bar, Clipboard, Clean URL, Cut & paste, Quit & close protection, Smooth scrolling, Invert mouse scrolling, Disable mouse acceleration, Music app blocker, Audio device priority. Leave the rest uninstalled: AeroSpace owns windows, Karabiner owns keys, Homebrew and mise own installs (so not Vorssaint's own Homebrew, App updates or Uninstaller features), and bootstrap already keeps Spaces in a fixed order.

AeroSpace

- To pause tiling for screen sharing, press Option+Shift+Ö then Q. Run `aerospace enable on` to resume.

GitLab

- The first `git clone` from gitlab.com asks to confirm its host key. Compare it with the [SSH fingerprints GitLab publishes for gitlab.com](https://docs.gitlab.com/user/gitlab_com/#ssh-host-keys-fingerprints) before you answer yes.
- Run `glab auth configure-docker` once, so `docker` pulls from GitLab's container registry through glab. glab writes its credential helper to `~/.local/bin`.

Cloud and containers

- Bootstrap installs the reviewed `gcloud` CLI pin from `config/gcloud.json` through `mise run setup-gcloud`. It exposes only `~/.local/bin/gcloud` and runs it with mise's Python `3.14`. Browser sign-in with `gcloud auth application-default login` and cluster access stay at first use.
- Run `colima start` before you need Docker and `colima stop` after. Nothing starts the VM at login, and a running VM holds up to 8 GiB of RAM.

Cursor CLI

- Run `cursor-agent login` from a terminal and pick the team in the browser.
  Then run `mise run setup-cursor` in the clone. It merges the settings
  and checks the cask and the privacy mode the sign-in recorded.
- After a change to either Claude Code fragment, run `mise run setup-claude`
  before `mise run setup-cursor`. Bootstrap runs them in that order.
  If the merged Claude Code denies are missing or incomplete, Cursor CLI
  setup stops before writing. It never runs Claude Code plugin setup.
- Cursor CLI setup adds applicable Claude Code denies, including local
  and managed denies. It does not copy allows or asks. Both setups keep
  old permissions, so remove obsolete entries locally in both files.
  Cursor CLI setup sets `channel` to `static` and `approvalMode` to
  `auto-review`. `Write(~/projects/**/*.worktrees/**)` allows edit-tool
  writes in worktrees. It does not protect the main checkout.
- Run `cursor-agent mcp list`, then `cursor-agent mcp login <server>` for each of `linear`, `grafana`, `notion` and `wiz` that it says needs sign-in. Leave Wiz's write scope unticked. A sign-in holds for one repo or worktree and its subfolders, or for one folder outside any repo, so repeat this step in each new one.
- Rerun `mise run setup-agents` from a terminal, not from an agent session.
  It reports missing or incorrect agent links by path. It leaves local files
  and broken skill links in place.

`mise run setup-cursor-skills` is a separate task. Bootstrap still installs
the Claude Code plugin, so running the task can expose the same skills twice.
The task links each folder in the pinned `.claude-plugin/plugin.json` export
list into `~/.cursor/skills`. It keeps checkouts and its link record under
`~/.local/share/dotfiles/cursor-skills`. Review the upstream changes and the
export diff before editing `config/cursor-skills.rev`. Rerun the task to
apply the pin. Review removed exports and stale links by hand. The task
never prunes them. Routine updates do not run it.

Connector checks

Setup and routine updates no longer warn about renamed connector tools.
After sign-in and after connector or policy changes, check each agent separately.

- In the clone, run `bin/check-claude-denies home/.claude/settings.work.json`.
  It costs one model call and checks only Claude Code tool names. It can
  exit successfully with skipped servers. Those servers remain unverified.
- In the signed-in directory, run `cursor-agent mcp list-tools <server>`
  for each Cursor CLI server. Compare the names with the `Mcp` denies in
  `~/.config/cursor/cli-config.json`.

Extra GitHub accounts

- Register `~/.ssh/id_ed25519_github.pub` once per account, as an authentication key and as a signing key.

## Keeping it current

```sh
mise run update:all
```

On a new Mac, preview the upgrades in the clone with `mise upgrade --global --dry-run`
and `bin/brew-packages upgrade --dry-run`. If a project defines its own
`update:all`, use `mise -C "$HOME" run update:all` to select the global task.

`update:all` runs these tasks in order:

1. `update:dotfiles` fast-forwards this repo on `main`.
2. `update:tools` updates mise, refreshes its zsh completion, upgrades global tools, lists outdated herdr integrations, runs `ca:refresh` and runs `mise run setup-gcloud -- --upgrade`.
3. `update:apps` upgrades packages in `Brewfile` and other installed Homebrew packages, including hand installs.
4. `update:unslop` refreshes the shared writing rules and prints the diff.
5. Every global `post-update:*` task runs, including tasks in `~/.config/mise/conf.d`.

A failed task doesn't stop the ones after it. `update:all` runs them all, then
exits non-zero and names each task that failed. A failed `update:dotfiles` is
the exception and stops it at once, because `update:unslop` writes a tracked
file and must not write onto a stale checkout.

Routine updates leave project pins and lockfiles alone. Run `mise upgrade`
in a project to upgrade its tools. A pull changes files behind existing
links. Run `mise bootstrap` in the clone to add links, apply macOS defaults
or merge agent settings. See [Rerunning](#rerunning) before doing so.

`mise run setup-gcloud -- --upgrade` applies a changed reviewed pin in
`config/gcloud.json` and keeps the previous SDK under
`~/.local/share/gcloud/versions`. Run `bin/setup-gcloud --rollback` to
restore the previous version. Before updating `config/gcloud.json` to a new
`gcloud` release, verify the archive against Google's published SHA-256
digest and wait at least seven days after its release date.

After a CA rotation, run `mise run ca:refresh`. It exports the System keychain's CAs and
updates every mise JDK, including project versions. If an import fails,
it still tries the other JDKs and reports the failure.

The installer and `ca:refresh` stop before updating certificates if
`$COLIMA_HOME/_lima/_config/override.yaml` is a link or differs from the
generated file. Inspect it and move it aside before retrying. Keep local
settings outside the generated file.

`post-update:cursor` prints a reminder
when `cursor-agent --version` differs from the version the last passing model
check recorded, or when no passing run is recorded, and that line never fails
the task. It then runs `bin/check-cursor`, which fails when a self-update
shadows the Homebrew cask or the privacy mode is not 1 or 2.

Run `colima restart` when the certificate export requests it, even if a
later JDK import fails. A change to the tracked Colima template reaches an existing VM only
after `colima delete` and a fresh `colima start`.

`update:apps` restarts AeroSpace when the running version
differs from the installed one's. The first restart may ask to let the terminal
control AeroSpace; allow it.

What no task can do:

- Karabiner-Elements, Ghostty and Vorssaint update through their own updaters. `update:apps` skips them: it doesn't pass `--greedy`, and it sets `HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS`.
- AeroSpace may lose its Accessibility grant when an update replaces it. Re-grant it. After an update from outside `update:apps`, quit and reopen AeroSpace or run `update:apps`.

## Rerunning

Run `sh install.sh` in the clone to retry the installer. It reuses the
existing Git setup and runs bootstrap again. It retries a missing private
`.scratch` clone after bootstrap links the SSH config. A failed private
clone only prints a warning. The installer never pulls either checkout.

Run `mise bootstrap` in a prepared clone to apply the current checkout
without the installer logins. It clears both Dock pin lists, repeats
app setup and validates an active `gcloud` SDK without upgrading it.

The `pre-packages` hook runs `bin/brew-packages` against `Brewfile` with
`--no-upgrade`. It prefers Workbrew's `brew` and uses Homebrew's otherwise.
A failed Brewfile install stops bootstrap before links, defaults and app
setup. If brew requires
consent for a package, review it before retrying. `--yes` does not grant
tap trust. SketchyBar and Borders build from source. Vault stays out of
the install until both the tap and the release have approval. Keep the
existing pin.

Global tool defaults in `config/mise/config.toml` honor project pins inside
repositories, including `.terraform-version` beside Node and Rust version
files. Global Terraform CLI stays out of `config/mise/config.toml` until a
release has approval.

Git reads `~/.config/git/config` before `~/.gitconfig`. Later single values
can override the identity or signing key. Run `git config --show-origin --list`
in the affected repo before editing the local files by hand. Avoid
`git config --global`. It can write through the link into this checkout.

To add a directory profile, run `mise run setup-git` in the clone. Enter
`dir=email[=github|gitlab]` with an absolute or `~/` path. Separate profiles
with commas. The default identity signs with the GitLab key. A profile
that omits the provider uses the GitHub key. Setup reuses the default in
`~/.gitconfig-local` and stops if a profile conflicts with an existing file.

`mise run check` parses the manifest and tests setup and updates in disposable
homes with external commands stubbed. It does not run live connector checks.

## Layout

- `mise.toml` declares file and directory links, macOS defaults, hooks and tasks that need the clone. Bootstrap links Docker plugins and runs `setup-gcloud` between the two agent settings tasks.
- `Brewfile` lists the Homebrew packages.
- `config/mise/config.toml` holds tools, settings, environment variables, the JDK import hook and global tasks. Only the file links into `~/.config/mise/`. Local settings and `conf.d` stay beside it.
- `config/`: mirrors `~/.config`. `home/`: mirrors `$HOME` for everything outside `~/.config`. `bin/`: scripts on PATH.
- `install.sh`, `tests/smoke.sh`.

Planning lives in a private repo cloned at `.scratch/`, ignored here. See
`docs/agents/` for how agents work in this repo and `CONTEXT.md` for the
vocabulary.
