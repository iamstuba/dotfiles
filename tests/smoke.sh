#!/bin/sh
# Smoke test: parses the manifest and runs every script, dry or, for the
# installer and setup-git, for real against stubs. One file, extended by each
# area, so `mise run check` stays one command.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

# mise looks for config in every directory above the one it runs in, and a
# clone under a bootstrapped HOME has ~/.config/mise/config.toml above it. A
# temp HOME does not hide that file, so every mise run below that is meant to
# see only this repo stops its search here.
mise_ceiling=$(dirname "$root")

fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok   %s\n' "$*"; }

for f in install.sh tests/smoke.sh bin/* home/.local/bin/*; do
  [ -f "$f" ] || continue
  case "$(head -n 1 "$f")" in
    *bash*) bash -n "$f" || fail "syntax $f" ;;
    *) sh -n "$f" || fail "syntax $f" ;;
  esac
done
# The zsh files carry no shebang, because they are sourced and never run.
if command -v zsh >/dev/null 2>&1; then
  for f in home/.zshenv config/zsh/.zshenv config/zsh/.zprofile config/zsh/.zshrc \
           config/zsh/aliases.zsh config/zsh/functions.zsh; do
    [ -f "$f" ] || continue
    zsh -n "$f" || fail "syntax $f"
  done
fi
ok "syntax"

# Every tracked TOML and YAML file reaches python through `yq -o json`. A
# fresh Mac's python is the CLT's 3.9, which carries json and neither tomllib
# nor PyYAML, so this block and the two YAML probes below skipped on every
# machine this repo has ever run on. yq is in [tools]; the guard below is what
# catches its absence, because the inventory block at the end only checks that
# tools resolved on a machine that has mise.
command -v yq >/dev/null 2>&1 \
  || fail "yq is not on PATH; it is in [tools] and every config probe here reads through it"

# One file at a time, and never as `yq ... | python3`. This file is sh with
# set -eu and no pipefail, so a pipeline reports only python's status and a yq
# failure would pass the moment the python side tolerated empty stdin.
root_json=$(yq -p toml -o json mise.toml) || fail "mise.toml does not parse"
global_json=$(yq -p toml -o json config/mise/config.toml) || fail "config/mise/config.toml does not parse"
work_json=$(yq -p toml -o json config/mise/config.work.toml) || fail "config/mise/config.work.toml does not parse"
global_personal_json=$(yq -p toml -o json config/mise/config.personal.toml) || fail "config/mise/config.personal.toml does not parse"
root_work_json=$(yq -p toml -o json mise.work.toml) || fail "mise.work.toml does not parse"
personal_json=$(yq -p toml -o json mise.personal.toml) || fail "mise.personal.toml does not parse"
colima_template=home/.local/share/colima/_templates/default.yaml
colima_json=$(yq -p yaml -o json "$colima_template") || fail "$colima_template does not parse"

# The shell area's tracked TOML, each one optional and each parsed on its own
# so a failure names the file. Absent is the JSON null, never an empty string:
# empty would let a yq that exited 0 with no output skip a file quietly, which
# is the failure this whole port exists to remove.
starship_json=null yazi_json=null tuicr_json=null
if [ -f config/starship.toml ]; then
  starship_json=$(yq -p toml -o json config/starship.toml) || fail "config/starship.toml does not parse"
fi
if [ -f config/yazi/theme.toml ]; then
  yazi_json=$(yq -p toml -o json config/yazi/theme.toml) || fail "config/yazi/theme.toml does not parse"
fi
if [ -f config/tuicr/config.toml ]; then
  tuicr_json=$(yq -p toml -o json config/tuicr/config.toml) || fail "config/tuicr/config.toml does not parse"
fi

ROOT_JSON=$root_json ROOT_WORK_JSON=$root_work_json PERSONAL_JSON=$personal_json GLOBAL_JSON=$global_json WORK_JSON=$work_json \
GLOBAL_PERSONAL_JSON=$global_personal_json \
STARSHIP_JSON=$starship_json YAZI_JSON=$yazi_json TUICR_JSON=$tuicr_json \
python3 - <<'PY' || fail "manifest shape"
import sys, os, json, pathlib, re

root = json.loads(os.environ["ROOT_JSON"])
global_cfg = json.loads(os.environ["GLOBAL_JSON"])
work = json.loads(os.environ["WORK_JSON"]) or {}  # yq reads an empty file as null
root_work = json.loads(os.environ["ROOT_WORK_JSON"])
personal = json.loads(os.environ["PERSONAL_JSON"])
global_personal = json.loads(os.environ["GLOBAL_PERSONAL_JSON"])
errs = []

if "dotfiles" in global_cfg or "bootstrap" in global_cfg:
    errs.append("global file carries dotfiles or bootstrap; those belong in mise.toml")
if "tools" in global_cfg and next(iter(global_cfg["tools"])) != "node":
    errs.append("node must be the first tool so npm: tools run on it")
if "tools" in root:
    errs.append("repo-root file carries tools; they are only on PATH inside the clone")
if set(work) - {"tools", "env", "settings", "hooks", "tasks"}:
    errs.append(f"overlay carries unexpected tables: {sorted(set(work) - {'tools', 'env', 'settings', 'hooks', 'tasks'})}")
# The JDK import is the one hook. Any other runs after every install of
# anything, anywhere, on the work Mac.
if set(work.get("hooks", {})) - {"postinstall"}:
    errs.append(f"work overlay's hooks are {sorted(work['hooks'])}, not only postinstall")
# A block named after a config.toml task may carry depends or depends_post
# and nothing else, for the reason config.personal.toml's blocks may not.
for name, task in work.get("tasks", {}).items():
    if name in global_cfg.get("tasks", {}) and not set(task) <= {"depends", "depends_post"}:
        errs.append(f"config.work.toml's {name} carries {sorted(task)}, not only depends or depends_post")
    # Cursor CLI's half may depend on herdr's, which config.toml defines.
    for dep in task.get("depends", []):
        if dep not in work.get("tasks", {}) and dep != "setup-agents:herdr":
            errs.append(f"config.work.toml's {name} runs {dep} before it, which the file never defines")
    for dep in task.get("depends_post", []):
        if dep not in work.get("tasks", {}):
            errs.append(f"config.work.toml's {name} runs {dep} after it, which the file never defines")
# Only the work Mac uses gitlab.com, so glab's env lives in this overlay and
# nowhere a personal Mac loads.
if work.get("env", {}).get("GLAB_SEND_TELEMETRY") != "0":
    errs.append("work overlay does not set GLAB_SEND_TELEMETRY = \"0\", so glab reports usage")
if work.get("env", {}).get("GLAB_CONFIG_DIR") != "{{ env.HOME }}/.config/glab-cli":
    errs.append("work overlay does not pin GLAB_CONFIG_DIR to ~/.config/glab-cli, so a GUI-launched glab misses the login")
# Every work tool, by what follows its backend prefix, so the same repo under
# another backend is caught too. The repo's owner stays in, so one owner's
# cli does not claim every other */cli. A personal Mac loads these files.
def bare_name(key):
    return key.split(":", 1)[-1]
# A registry short name such as lima names no owner, so it is the same tool as
# any key whose last path segment it equals, aqua:lima-vm/lima included.
def is_short(key):
    return ":" not in key and "/" not in key
def last_segment(key):
    return bare_name(key).rsplit("/", 1)[-1]
def work_twin(key):
    for wk in work.get("tools", {}):
        if bare_name(wk) == bare_name(key):
            return wk
        if (is_short(wk) or is_short(key)) and last_segment(wk) == last_segment(key):
            return wk
    return None
for name, cfg in (("config/mise/config.toml", global_cfg), ("config/mise/config.personal.toml", global_personal)):
    for key in cfg.get("tools", {}):
        twin = work_twin(key)
        if twin:
            errs.append(f"{name} declares {key}, and {twin} belongs only in config.work.toml")
for name, cfg in (("config/mise/config.toml", global_cfg), ("config/mise/config.personal.toml", global_personal)):
    for key in set(cfg.get("env", {})) & set(work.get("env", {})):
        errs.append(f"{name} sets {key}, which belongs only in config.work.toml")
# docker writes ~/.docker/config.json itself, tokens and credHelpers included,
# so nothing links into ~/.docker. A credsStore from the osxkeychain helper
# covers ECR's fallback login, so the ECR helper stays out.
for name, cfg in (("mise.toml", root), ("mise.work.toml", root_work), ("mise.personal.toml", personal)):
    for target in cfg.get("dotfiles", {}):
        if target == "~/.docker" or target.startswith("~/.docker/"):
            errs.append(f"{name} links {target}, so docker's own tokens and credHelpers would land in the clone")
for name, cfg in (("config/mise/config.toml", global_cfg), ("config/mise/config.work.toml", work),
                  ("config/mise/config.personal.toml", global_personal)):
    for key in cfg.get("tools", {}):
        if "ecr-credential-helper" in key or "ecr-login" in key:
            errs.append(f"{name} declares {key}; docker login's ECR fallback uses the keychain helper")
if set(root_work) - {"dotfiles", "tasks"}:
    errs.append(f"repo-root overlay carries more than its links and tasks: {sorted(set(root_work) - {'dotfiles', 'tasks'})}")
# A block named after a mise.toml task may carry depends_post and nothing
# else, for the reason config.personal.toml's blocks may not.
for name, task in root_work.get("tasks", {}).items():
    if name in root.get("tasks", {}) and set(task) != {"depends_post"}:
        errs.append(f"mise.work.toml's {name} carries {sorted(task)}, not only depends_post")
    for dep in task.get("depends_post", []):
        if dep not in root_work.get("tasks", {}):
            errs.append(f"mise.work.toml's {name} runs {dep} after it, which the file never defines")
# setup-claude is in mise.toml, and a commandless block layers onto a task
# only from the same half of the manifest, so one here would do nothing.
if "setup-claude" in work.get("tasks", {}):
    errs.append("config/mise/config.work.toml defines setup-claude, which layers onto nothing; it belongs in mise.work.toml")
# One row links the global overlay, and without it the work overlay stops
# loading. The rest are work-only files. Any other row belongs in mise.toml or
# mise.personal.toml.
work_links = {
    "~/.config/mise/config.work.toml": "config/mise/config.work.toml",
    "~/.local/share/colima/_templates/default.yaml": "home/.local/share/colima/_templates/default.yaml",
    "~/.cursor/mcp.json": "home/.cursor/mcp.json",
    "~/AGENTS.md": "home/.agents/AGENTS.md",
}
if root_work.get("dotfiles", {}) != work_links:
    errs.append(f"mise.work.toml's dotfiles are {root_work.get('dotfiles', {})}, not {work_links}, so the work overlay stops loading, loses a link or carries another Mac's")
for target in root_work.get("dotfiles", {}):
    if target in root.get("dotfiles", {}):
        errs.append(f"{target} is in both mise.toml and mise.work.toml, so personal gets it too")
# LibreWolf replaced Zen, so neither file may name Zen again, even in a comment.
for name in ("mise.toml", "mise.work.toml"):
    if re.search(r"\bzen\b", pathlib.Path(name).read_text(), re.I):
        errs.append(f"{name} names Zen, which LibreWolf replaced")
# The personal overlay adds dotfiles and hooks. One also in mise.toml would
# reach the work Mac anyway, which is the one thing this file exists to prevent.
if set(personal) - {"dotfiles", "bootstrap"}:
    errs.append(f"personal overlay carries unexpected tables: {sorted(set(personal) - {'dotfiles', 'bootstrap'})}")
if set(personal.get("bootstrap", {})) - {"hooks"}:
    errs.append("personal overlay's bootstrap carries more than hooks")
if "remove-bundled-apps" not in json.dumps(personal.get("bootstrap", {}).get("hooks", {})):
    errs.append("personal overlay no longer runs remove-bundled-apps")
if "remove-bundled-apps" in json.dumps(root.get("bootstrap", {}).get("hooks", {})):
    errs.append("mise.toml runs remove-bundled-apps, so the work Mac loses its apps too")
if "librewolf-policies" not in json.dumps(personal.get("bootstrap", {}).get("hooks", {})):
    errs.append("personal overlay no longer runs librewolf-policies, so Proton Pass and Refined GitHub never install")
if "librewolf-policies" in json.dumps(root.get("bootstrap", {}).get("hooks", {})):
    errs.append("mise.toml runs librewolf-policies, so the work Mac gets a LibreWolf domain")
for target in personal.get("dotfiles", {}):
    if target in root.get("dotfiles", {}):
        errs.append(f"{target} is in both mise.toml and mise.personal.toml, so work gets it too")
if "~/.config/mise/config.personal.toml" not in personal.get("dotfiles", {}):
    errs.append("mise.personal.toml no longer links config.personal.toml, so a personal Mac loses pi")

# pi is personal-only. Anything of pi's in either half of the manifest reaches
# the work Mac, because mise cannot switch off what a loaded file declares.
def strings(x):
    if isinstance(x, str):
        yield x
    elif isinstance(x, dict):
        for v in x.values():
            yield from strings(v)
    elif isinstance(x, list):
        for v in x:
            yield from strings(v)

# Each tool's registry names, the directory its links live under, and a task
# line that runs it or names that directory.
personal_only = {
    "pi": (("pi", "pi-coding-agent"), "~/.pi",
           re.compile(r"(?:^|[\s;&|(`])pi(?:\s|$)|~/\.pi\b")),
}
for name, cfg in (("config/mise/config.toml", global_cfg), ("mise.toml", root)):
    for tool, (keys, link_dir, cmd) in personal_only.items():
        for key in cfg.get("tools", {}):
            if re.split(r"[:/]", key)[-1] in keys:
                errs.append(f"{name} declares {key}; {tool} is in config.personal.toml")
        for target in cfg.get("dotfiles", {}):
            if target == link_dir or target.startswith(link_dir + "/"):
                errs.append(f"{name} links {target}; {tool}'s links are in mise.personal.toml")
        for text in strings([cfg.get("tasks", {}), cfg.get("bootstrap", {}).get("hooks", {})]):
            for line in text.splitlines():
                if cmd.search(line):
                    errs.append(f"{name} runs {tool}: {line.strip()!r}")
    if "pi" in cfg.get("settings", {}).get("minimum_release_age_excludes", []):
        errs.append(f"{name} excludes pi from the release age; config.personal.toml does")
# Cursor CLI is work-only, so its links and tasks live in the two work files.
# Each tool's registry names, the paths its links take, and a task line that
# runs it or names one of those paths.
work_only = {
    "Cursor CLI": (("cursor-cli", "cursor-agent"), ("~/.cursor", "~/.config/cursor", "~/AGENTS.md"),
                   re.compile(r"cursor-agent|(?:~|\$HOME|\$\{HOME\})/(?:\.cursor|\.config/cursor|AGENTS\.md)\b")),
}
for name, cfg in (("mise.toml", root), ("mise.personal.toml", personal),
                  ("config/mise/config.toml", global_cfg), ("config/mise/config.personal.toml", global_personal)):
    for tool, (keys, link_paths, cmd) in work_only.items():
        for key in cfg.get("tools", {}):
            if re.split(r"[:/]", key)[-1] in keys:
                errs.append(f"{name} declares {key}; {tool} is in Brewfile.work")
        for target in cfg.get("dotfiles", {}):
            if any(target == p or target.startswith(p + "/") for p in link_paths):
                errs.append(f"{name} links {target}; {tool}'s links are in mise.work.toml")
        for text in strings([cfg.get("tasks", {}), cfg.get("bootstrap", {}).get("hooks", {})]):
            for line in text.splitlines():
                if cmd.search(line):
                    errs.append(f"{name} runs {tool}: {line.strip()!r}")
# herdr runs on both Macs, so the shared half holds its link and setup task,
# and neither personal file names either. The Brewfile check below finds its
# package.
if root.get("dotfiles", {}).get("~/.config/herdr/config.toml") != "config/herdr/config.toml":
    errs.append("mise.toml does not link ~/.config/herdr/config.toml, so herdr runs on its defaults, every call home on")
for target in personal.get("dotfiles", {}):
    if target == "~/.config/herdr" or target.startswith("~/.config/herdr/"):
        errs.append(f"mise.personal.toml links {target}; herdr's links are in mise.toml")
if "herdr" in global_personal.get("tools", {}):
    errs.append("config.personal.toml declares herdr; the shared Brewfile installs it")
if "setup-agents:herdr" in global_personal.get("tasks", {}):
    errs.append("config.personal.toml defines setup-agents:herdr, so a work Mac loses herdr's integration")
if "setup-agents:herdr" not in global_cfg.get("tasks", {}).get("setup-agents", {}).get("depends", []):
    errs.append("config.toml's setup-agents does not depend on setup-agents:herdr, so no Mac installs herdr's integration")
pi_setup = global_personal.get("tasks", {}).get("setup-agents:pi", {})
if "setup-agents:herdr" not in pi_setup.get("depends", []):
    errs.append("setup-agents:pi does not depend on setup-agents:herdr, so `herdr integration install pi` can run before herdr is set up")
if "setup-agents:pi" in global_personal.get("tasks", {}).get("setup-agents", {}).get("depends_post", []):
    errs.append("config.personal.toml runs setup-agents:pi as depends_post, so herdr's half runs twice")

# The global personal overlay holds pi's tool and tasks. A block named after
# a config.toml task may carry depends or depends_post and nothing else: run
# or description there replaces the task instead of adding to it.
if set(global_personal) - {"tools", "settings", "tasks"}:
    errs.append(f"config.personal.toml carries unexpected tables: {sorted(set(global_personal) - {'tools', 'settings', 'tasks'})}")
for name, task in global_personal.get("tasks", {}).items():
    if name in global_cfg.get("tasks", {}) and not set(task) <= {"depends", "depends_post"}:
        errs.append(f"config.personal.toml's {name} carries {sorted(task)}, not only depends or depends_post")
    # pi's own task may depend on herdr's, which config.toml defines.
    added = task.get("depends", []) if name in global_cfg.get("tasks", {}) else []
    for dep in added + task.get("depends_post", []):
        if dep not in global_personal.get("tasks", {}):
            errs.append(f"config.personal.toml's {name} runs {dep}, which the file never defines")

for target, src in {**root.get("dotfiles", {}), **personal.get("dotfiles", {}), **root_work.get("dotfiles", {})}.items():
    source = src if isinstance(src, str) else src.get("source", "")
    if any(c in target + source for c in "*?["):
        errs.append(f"wildcard in dotfiles entry {target}")
    if not pathlib.Path(source).exists():
        errs.append(f"dotfiles source missing: {source} (each area adds its own lines)")

for domain, keys in root["bootstrap"]["macos"].get("defaults", {}).items():
    for key, value in keys.items():
        if not isinstance(value, (bool, int, float, str)):
            errs.append(f"defaults {domain}.{key} is a {type(value).__name__}; mise skips arrays and dicts")
    # A sandboxed app's domain lives in its container, which a terminal
    # without Full Disk Access cannot write, and the failed write stops
    # bootstrap. A fresh Mac may not have the container yet, so the domains
    # already seen failing are named too.
    if domain in {"com.apple.Siri"} or (pathlib.Path.home() / "Library/Containers" / domain).is_dir():
        errs.append(f"defaults {domain} lives in a sandbox container, so bootstrap cannot write it without Full Disk Access")

# Onboarding state and usage history would carry this Mac's state to the next
# one. The audio priority device lists would too, and the scalar check above
# already refuses them.
vorssaint = root["bootstrap"]["macos"].get("defaults", {}).get("com.vorssaint.utils", {})
for key in {"hasOnboarded", "commandBarQueryHabits", "commandBarUsage"} & set(vorssaint):
    errs.append(f"defaults com.vorssaint.utils.{key} is this Mac's state, not a setting")
# The app stores the hold as a float, and mise would write 250 as an integer.
if not isinstance(vorssaint.get("quitProtectionQuitHoldDurationMs"), float):
    errs.append("defaults com.vorssaint.utils.quitProtectionQuitHoldDurationMs is missing or not a float")

hooks = set(root["bootstrap"].get("hooks", {}))
if hooks != {"pre-packages", "post-defaults", "final"}:
    errs.append(f"hooks are {sorted(hooks)}")

# Homebrew packages live in the Brewfiles, and mise's brew managers are off.
# A brew: or brew-cask: entry would bring back mise pouring bottles.
for name, cfg in (("mise.toml", root), ("mise.work.toml", root_work), ("mise.personal.toml", personal),
                  ("config/mise/config.toml", global_cfg), ("config/mise/config.work.toml", work),
                  ("config/mise/config.personal.toml", global_personal)):
    for key in cfg.get("bootstrap", {}).get("packages", {}):
        if key.split(":", 1)[0] in ("brew", "brew-cask"):
            errs.append(f"{name} declares {key}; Homebrew packages belong in a Brewfile")

# Each Brewfile stays a plain list: one tap, brew or cask with a quoted name,
# and greedy: true only on a cask.
brewfile_line = re.compile(r'(tap|brew|cask) "([^"\s]+)"(, greedy: true)?(\s+#.*)?')
brew_names = {}
for p in sorted(pathlib.Path(".").glob("Brewfile*")):
    for n, line in enumerate(p.read_text().splitlines(), 1):
        if re.fullmatch(r"\s*(#.*)?", line):
            continue
        m = brewfile_line.fullmatch(line)
        if not m or (m.group(3) and m.group(1) != "cask"):
            errs.append(f"{p}:{n} is not one tap, brew or cask with a quoted name, greedy: true only on a cask: {line!r}")
        elif m.group(1) != "tap":
            brew_names[m.group(2).rsplit("/", 1)[-1]] = f"{p}:{n}"
            if m.group(2) == "herdr" and p.name != "Brewfile":
                errs.append(f"{p}:{n} installs herdr, which the shared Brewfile installs for both Macs")
            if m.group(2) == "cursor-cli" and p.name != "Brewfile.work":
                errs.append(f"{p}:{n} installs cursor-cli, which only the work Mac gets")
if "herdr" not in brew_names:
    errs.append("no Brewfile installs herdr, so neither Mac gets it")
if "cursor-cli" not in brew_names:
    errs.append("no Brewfile installs cursor-cli, so the work Mac has no Cursor CLI")
# No tool from two sources. A renamed tool, such as git-delta against delta,
# slips through, so each move drops its mise entry in the same commit.
for name, cfg in (("config/mise/config.toml", global_cfg), ("config/mise/config.work.toml", work),
                  ("config/mise/config.personal.toml", global_personal)):
    for key in cfg.get("tools", {}):
        if last_segment(key) in brew_names:
            errs.append(f"{name} declares {key}, and {brew_names[last_segment(key)]} installs it from Homebrew")

age = global_cfg.get("settings", {}).get("minimum_release_age")
if not isinstance(age, str):
    errs.append(f"minimum_release_age must be a duration string, got {age!r}")

# Every tracked TOML the shell area added, parsed rather than diffed. A file
# that does not parse never reaches here: yq refuses it above and names it.
for path, var in (("config/starship.toml", "STARSHIP_JSON"),
                  ("config/yazi/theme.toml", "YAZI_JSON"),
                  ("config/tuicr/config.toml", "TUICR_JSON")):
    cfg = json.loads(os.environ[var])
    if cfg is None:
        continue
    p = pathlib.Path(path)
    if path == "config/starship.toml":
        selected = cfg.get("palette")
        if selected and selected not in cfg.get("palettes", {}):
            errs.append(f"starship selects palette {selected!r}, which it does not define")
    if path == "config/yazi/theme.toml":
        # Parsing is not enough. A fetch through a markdown converter once
        # stripped every Nerd Font glyph from this file and it still parsed,
        # which would have shipped yazi with no separators and no icons.
        glyphs = sum(1 for c in p.read_text() if 0xE000 <= ord(c) <= 0xF8FF)
        if glyphs < 8:
            errs.append(f"{path} carries {glyphs} private-use glyphs, expected at least 8")
        # yazi 26 refuses the whole file over one rule keyed on name, and
        # upstream's copy still has four of them.
        for rule in cfg.get("filetype", {}).get("rules", []):
            if "name" in rule:
                errs.append(f"{path} has a [filetype] rule keyed on name; yazi wants url")

for name in ("bootstrap", "setup-git", "setup-claude", "refresh-unslop", "refresh-herdr-plugin", "check"):
    if name not in root.get("tasks", {}):
        errs.append(f"repo-root task missing: {name}")
for name in ("update:tools", "update:apps", "update:plugins", "update:dotfiles", "update:unslop", "update:all", "setup-agents", "setup-completions"):
    if name not in global_cfg.get("tasks", {}):
        errs.append(f"global task missing: {name}")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PY
ok "manifest shape"

# Colima's template, read as data because a personal Mac has no Colima to
# run. The probe checks values and allows other keys, so it still passes if
# the file becomes Colima's full default. It wants one mount, because the
# default mounts all of $HOME writable.
COLIMA_JSON=$colima_json SRC=$colima_template python3 - <<'PY' || fail "Colima template"
import json, os, sys
cfg = json.loads(os.environ["COLIMA_JSON"]) or {}
src = os.environ["SRC"]
errs = []
want = {
    "runtime": "docker", "vmType": "vz", "cpu": 4, "memory": 8, "disk": 60,
    "rosetta": False, "autoActivate": False, "sshConfig": False,
    "mounts": [{"location": "~/projects", "writable": True}],
}
for key, value in want.items():
    if cfg.get(key) != value:
        errs.append(f"{src}: {key} is {cfg.get(key)!r}, not {value!r}")
# Docker's default bridge and pools can overlap routes the Mac already has.
docker = cfg.get("docker") or {}
if docker.get("bip") != "10.200.0.1/24":
    errs.append(f"{src}: docker.bip is {docker.get('bip')!r}, not '10.200.0.1/24'")
if docker.get("default-address-pools") != [{"base": "10.201.0.0/16", "size": 24}]:
    errs.append(f"{src}: docker.default-address-pools is {docker.get('default-address-pools')!r}, not one 10.201.0.0/16 pool of /24s")
provision = cfg.get("provision") or []
if len(provision) != 1 or provision[0].get("mode") != "system":
    errs.append(f"{src}: provision is {provision!r}, not one system entry")
else:
    lines = {l.strip() for l in str(provision[0].get("script", "")).splitlines()}
    for cmd in ("timedatectl set-ntp false", "pro config set apt_news=false",
                "systemctl disable --now ua-timer.timer"):
        if cmd not in lines:
            errs.append(f"{src}: the provision script does not run {cmd!r}")
for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PY
ok "Colima template"

# HOME is a temp directory so nothing on this Mac is read as state.
tmp_home=$(mktemp -d)
trap 'rm -rf "$tmp_home"' EXIT

out=$(HOME=$tmp_home sh bin/macos-post-defaults --dry-run) || fail "macos-post-defaults --dry-run"
echo "$out" | grep -q 'persistent-apps -array' || fail "post-defaults: Dock array write missing"
echo "$out" | grep -q 'dict-add 64 ' || fail "post-defaults: hotkey 64 missing"
echo "$out" | grep -q 'dict-add 65 ' || fail "post-defaults: hotkey 65 missing"
ok "macos-post-defaults --dry-run"

HOME=$tmp_home sh bin/remove-bundled-apps --dry-run >/dev/null || fail "remove-bundled-apps --dry-run"
# The --bogus calls set DRY_RUN=1, so a parser that wrongly accepts the
# argument still only prints and leaves this Mac alone.
DRY_RUN=1 sh bin/remove-bundled-apps --bogus >/dev/null 2>&1 && fail "remove-bundled-apps: unknown argument accepted"
ok "remove-bundled-apps --dry-run"

# LibreWolf's policies. Firefox merges policy sources by top-level key, so the
# tracked ExtensionSettings replaces LibreWolf's whole block and must restate
# its "*" and uBlock Origin entries.
lw_plist=assets/librewolf-policies.plist
plutil -lint -s "$lw_plist" || fail "$lw_plist does not lint"
lw_json=$(plutil -convert json -o - "$lw_plist") || fail "$lw_plist does not convert to JSON"
lw_out=$(HOME=$tmp_home sh bin/librewolf-policies --dry-run) || fail "librewolf-policies --dry-run"
DRY_RUN=1 sh bin/librewolf-policies --bogus >/dev/null 2>&1 && fail "librewolf-policies: unknown argument accepted"
# A Mac without LibreWolf skips the bundled policies.json comparison. Set
# LIBREWOLF_APP to a fake bundle to run it there.
LW_JSON=$lw_json LW_OUT=$lw_out LW_APP=${LIBREWOLF_APP:-/Applications/LibreWolf.app} \
python3 - <<'PY' || fail "librewolf policies"
import json, os, pathlib, sys

policies = json.loads(os.environ["LW_JSON"])
errs = []
# The script and the plist each list the keys, so this compares the two.
# defaults import would wipe the keys Gecko writes, so only per-key writes pass.
written = []
for line in os.environ["LW_OUT"].splitlines():
    words = line.split()
    if words[:4] != ["+", "defaults", "write", "net.librewolf.librewolf"] or len(words) < 6:
        errs.append(f"librewolf-policies --dry-run printed {line[:80]!r}, not a defaults write of one key")
    else:
        written.append(words[4])
if sorted(written) != sorted(policies):
    errs.append(f"librewolf-policies writes {written}, but the plist holds {sorted(policies)}")
want = {"EnterprisePoliciesEnabled", "ExtensionSettings", "Homepage"}
if set(policies) != want:
    errs.append(f"plist top-level keys are {sorted(policies)}, not {sorted(want)}; each one overrides LibreWolf's own policy of that name")
if policies.get("EnterprisePoliciesEnabled") is not True:
    errs.append("EnterprisePoliciesEnabled is not true, so LibreWolf ignores its defaults domain")
if policies.get("Homepage") != {"StartPage": "previous-session"}:
    errs.append("Homepage is not just StartPage = previous-session, so the tabs do not come back")
ext = policies.get("ExtensionSettings", {})
addons = {
    "uBlock0@raymondhill.net",
    "78272b6fa58f4a1abaac99321d503a20@proton.me",
    "{a4c4eda4-fb84-4a84-b4a1-f7c1cbf2a1ad}",
}
if set(ext) != addons | {"*"}:
    errs.append(f"ExtensionSettings holds {sorted(ext)}, not *, uBlock Origin, Proton Pass and Refined GitHub")
for guid in sorted(addons & set(ext)):
    if ext[guid].get("installation_mode") != "normal_installed":
        errs.append(f"{guid} is not normal_installed, so it either never installs or cannot be disabled")
    # A URL naming another GUID would install whatever that listing is.
    if guid not in ext[guid].get("install_url", ""):
        errs.append(f"{guid}'s install_url does not name its own GUID")
if "locale" in ext.get("*", {}).get("allowed_types", ["locale"]):
    errs.append("ExtensionSettings * allows language packs, which LibreWolf blocks")
# Catches LibreWolf changing its own entries upstream, which the tracked block
# would otherwise silently undo.
app = pathlib.Path(os.environ["LW_APP"])
if app.exists():
    bundled = json.loads((app / "Contents/Resources/distribution/policies.json").read_text())
    for key, entry in bundled["policies"]["ExtensionSettings"].items():
        if ext.get(key) != entry:
            errs.append(f"ExtensionSettings {key} differs from {app.name}'s bundled policies.json; restate LibreWolf's entry")
else:
    print(f"skip LibreWolf bundled policies: {app} is missing")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PY
ok "librewolf policies"

# Which brew bin/brew-packages picks and which Brewfiles it names. Both brew
# paths point at stubs or at nothing, so the dry run never sees this Mac's.
bp=$tmp_home/brew-packages
mkdir -p "$bp"
printf '#!/bin/sh\nexit 0\n' >"$bp/workbrew"
printf '#!/bin/sh\nexit 0\n' >"$bp/homebrew"
chmod +x "$bp/workbrew" "$bp/homebrew"
brew_packages() { # $1: Workbrew's brew, $2: Homebrew's, $3: MISE_ENV, the rest: arguments
  bp_wb=$1 bp_hb=$2 bp_env=$3
  shift 3
  HOME=$tmp_home MISE_ENV=$bp_env DOTFILES_WORKBREW_BREW=$bp_wb DOTFILES_HOMEBREW_BREW=$bp_hb \
    sh bin/brew-packages "$@"
}
installer_line='NONINTERACTIVE=1 /bin/bash -c .*Homebrew/install'
for pick in both homebrew neither; do
  case $pick in
    both) wb=$bp/workbrew hb=$bp/homebrew want=$bp/workbrew ;;
    homebrew) wb=$bp/missing hb=$bp/homebrew want=$bp/homebrew ;;
    neither) wb=$bp/missing hb=$bp/missing want=$bp/missing ;;
  esac
  out=$(brew_packages "$wb" "$hb" work install --dry-run) || fail "brew-packages install --dry-run with $pick"
  echo "$out" | grep -qxF "+ (brew is $want)" || fail "brew-packages with $pick did not pick $want:
$out"
  echo "$out" | grep -qF "+ $want bundle check --no-upgrade --file=$root/Brewfile || $want bundle install --no-upgrade --file=$root/Brewfile" \
    || fail "brew-packages with $pick does not install the shared Brewfile through $want:
$out"
  if [ "$pick" = neither ]; then
    echo "$out" | grep -q "$installer_line" || fail "brew-packages with no brew does not run Homebrew's installer"
  elif echo "$out" | grep -q "$installer_line"; then
    fail "brew-packages with $pick runs Homebrew's installer"
  fi
done
for env in work personal; do
  case $env in work) other=personal ;; *) other=work ;; esac
  out=$(brew_packages "$bp/workbrew" "$bp/homebrew" "$env" install --dry-run) || fail "brew-packages install --dry-run under $env"
  echo "$out" | grep -qF -- "--file=$root/Brewfile.$env" || fail "brew-packages under MISE_ENV=$env misses Brewfile.$env"
  if echo "$out" | grep -qF -- "--file=$root/Brewfile.$other"; then
    fail "brew-packages under MISE_ENV=$env names Brewfile.$other"
  fi
done
out=$(brew_packages "$bp/workbrew" "$bp/homebrew" work upgrade --dry-run) || fail "brew-packages upgrade --dry-run"
[ "$(echo "$out" | grep -v '^+ (')" = "+ $bp/workbrew bundle install --file=$root/Brewfile
+ $bp/workbrew bundle install --file=$root/Brewfile.work
+ $bp/workbrew upgrade" ] || fail "brew-packages upgrade --dry-run printed:
$out"
printf '#!/bin/sh\necho "${HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS:-unset}" >>"%s/env"\n' "$bp" >"$bp/envbrew"
chmod +x "$bp/envbrew"
brew_packages "$bp/envbrew" "$bp/missing" work upgrade >/dev/null || fail "brew-packages upgrade with a stub brew"
[ "$(sort -u "$bp/env")" = 1 ] \
  || fail "brew-packages lets brew upgrade casks that update themselves: $(cat "$bp/env")"
brew_packages "$bp/missing" "$bp/missing" work upgrade --dry-run >/dev/null 2>&1 \
  && fail "brew-packages upgrade with no brew succeeded"
sh bin/brew-packages >/dev/null 2>&1 && fail "brew-packages: missing action accepted"
DRY_RUN=1 sh bin/brew-packages install --bogus >/dev/null 2>&1 && fail "brew-packages: unknown argument accepted"
ok "brew-packages --dry-run"

# The pre-packages hook, run the way mise runs it, against a brew-packages
# that fails. A brew failure must warn and leave the rest of bootstrap to run.
hook=$tmp_home/pre-packages
mkdir -p "$hook/bin"
printf '#!/bin/sh\necho "$@" >"%s/ran"\nexit 1\n' "$hook" >"$hook/bin/brew-packages"
chmod +x "$hook/bin/brew-packages"
hook_run=$(yq -r '.bootstrap.hooks."pre-packages".run' mise.toml) || fail "pre-packages hook has no run text"
hook_run=$(printf '%s' "$hook_run" | sed "s|{{ config_root }}|$hook|g")
(cd "$hook" && /bin/sh -o errexit -c "$hook_run" 2>"$hook/err") \
  || fail "pre-packages hook failed when brew-packages failed"
[ "$(cat "$hook/ran" 2>/dev/null)" = install ] || fail "pre-packages hook did not run brew-packages install"
grep -q 'brew-packages install failed' "$hook/err" || fail "pre-packages hook printed no warning: $(cat "$hook/err")"
ok "pre-packages hook warns when brew fails"

# update:apps quits LibreWolf before brew replaces its bundle, and reopens it
# after. It restarts an AeroSpace server whose version differs from its
# client's. The task text runs the way mise runs it, against stubs that log,
# so nothing on this Mac quits, opens or upgrades.
upd=$tmp_home/update-apps
mkdir -p "$upd/stubs" "$upd/dotfiles/bin"
: >"$upd/dotfiles/bin/brew-packages"
# Each stub logs its arguments, and the one named in UPD_FAIL exits 1.
for name in osascript open sh mise; do
  printf '#!/bin/sh\necho "%s $*" >>"$UPD_LOG"\n[ "$UPD_FAIL" != %s ]\n' "$name" "$name" >"$upd/stubs/$name"
done
printf '#!/bin/sh\n' >"$upd/stubs/sleep"
# The pgrep stub finds LibreWolf running on its first UPD_RUNNING_CHECKS calls,
# and AeroSpace on its first UPD_AS_RUNNING_CHECKS. It logs any other
# arguments, so a guard that lost -x or named another process fails the log
# comparison.
cat >"$upd/stubs/pgrep" <<'EOF'
#!/bin/sh
case "$*" in
  "-xq librewolf") count=$UPD_COUNT limit=$UPD_RUNNING_CHECKS ;;
  "-xq AeroSpace") count=$UPD_COUNT.as limit=${UPD_AS_RUNNING_CHECKS:-0} ;;
  *) echo "pgrep $*" >>"$UPD_LOG"; exit 1 ;;
esac
n=$(($(cat "$count" 2>/dev/null || echo 0) + 1))
echo "$n" >"$count"
[ "$n" -le "$limit" ]
EOF
# The aerospace stub prints the versions in UPD_AS_CLIENT and UPD_AS_SERVER,
# the way AeroSpace 0.22 does, and logs any call but --version.
cat >"$upd/stubs/aerospace" <<'EOF'
#!/bin/sh
[ "$*" = --version ] || { echo "aerospace $*" >>"$UPD_LOG"; exit 1; }
echo "aerospace CLI client version: $UPD_AS_CLIENT"
echo "AeroSpace.app server version: $UPD_AS_SERVER"
EOF
chmod +x "$upd"/stubs/*
upd_run=$(yq -r '.tasks."update:apps".run' config/mise/config.toml) || fail "update:apps has no run text"
update_apps() { # $1: how many pgrep calls find LibreWolf running, $2: the stub that fails
  : >"$upd/log"
  rm -f "$upd/count" "$upd/count.as"
  # The task runs from $upd, which holds no mise.toml, like ~. The repo root
  # would hide a task that never leaves the caller's directory.
  (cd "$upd" && PATH=$upd/stubs:/usr/bin:/bin DOTFILES=$upd/dotfiles UPD_LOG=$upd/log UPD_COUNT=$upd/count \
    UPD_RUNNING_CHECKS=$1 UPD_FAIL=${2:-} /bin/sh -o errexit -c "$upd_run" 2>"$upd/err")
}
upd_quit='osascript -e with timeout of 30 seconds -e tell application id "net.librewolf.librewolf" to quit -e end timeout'
# The mise stub logs too, so any mise call fails the log comparisons.
upd_upgrade="sh $upd/dotfiles/bin/brew-packages upgrade"
upd_open='open -b net.librewolf.librewolf'
upd_log_is() { # $1: the run, $2: the log it must have written
  [ "$(cat "$upd/log")" = "$2" ] || fail "update:apps $1 logged:
$(cat "$upd/log")"
}
upd_quiet() { # $1: the run
  [ -s "$upd/err" ] && fail "update:apps $1 wrote to stderr: $(cat "$upd/err")"
  return 0
}

update_apps 0 || fail "update:apps without LibreWolf exited nonzero"
upd_log_is "without LibreWolf" "$upd_upgrade"
upd_quiet "without LibreWolf"

update_apps 1 || fail "update:apps with LibreWolf exited nonzero"
upd_log_is "with LibreWolf" "$upd_quit
$upd_upgrade
$upd_open"
upd_quiet "with LibreWolf"

# A denied Automation prompt fails osascript, and the timeout must still name
# the problem rather than errexit ending the task with no message.
for failing in "" osascript; do
  run="with LibreWolf that never quits${failing:+ and a failing osascript}"
  update_apps 999 "$failing" && fail "update:apps upgraded $run"
  upd_log_is "$run" "$upd_quit
$upd_open"
  grep -qxF 'update:apps: LibreWolf did not quit; close it and rerun' "$upd/err" \
    || fail "update:apps $run printed: $(cat "$upd/err")"
done

update_apps 1 sh && fail "update:apps hid a failed upgrade"
upd_log_is "with a failed upgrade" "$upd_quit
$upd_upgrade
$upd_open"

update_apps 1 open || fail "update:apps failed an upgrade that worked because the reopen failed"
upd_log_is "with a failed reopen" "$upd_quit
$upd_upgrade
$upd_open"
upd_quiet "with a failed reopen"
ok "update:apps quits and reopens LibreWolf"

upd_as_quit='osascript -e with timeout of 30 seconds -e tell application id "bobko.aerospace" to quit -e end timeout'
upd_as_open='open -b bobko.aerospace'
update_aerospace() { # $1: how many pgrep calls find AeroSpace running, $2: the server version, $3: the stub that fails
  UPD_AS_RUNNING_CHECKS=$1 UPD_AS_CLIENT=0.22.2-Beta UPD_AS_SERVER=$2 update_apps 0 "${3:-}"
}
update_aerospace 1 0.22.2-Beta || fail "update:apps with a current AeroSpace exited nonzero"
upd_log_is "with a current AeroSpace" "$upd_upgrade"
upd_quiet "with a current AeroSpace"

update_aerospace 2 0.22.1-Beta || fail "update:apps with a stale AeroSpace exited nonzero"
upd_log_is "with a stale AeroSpace" "$upd_upgrade
$upd_as_quit
$upd_as_open"
upd_quiet "with a stale AeroSpace"

# A server that isn't running prints no server version.
update_aerospace 1 "" || fail "update:apps with no AeroSpace server exited nonzero"
upd_log_is "with no AeroSpace server" "$upd_upgrade"

update_aerospace 2 0.22.1-Beta sh && fail "update:apps hid a failed upgrade that left AeroSpace stale"
upd_log_is "with a failed upgrade and a stale AeroSpace" "$upd_upgrade
$upd_as_quit
$upd_as_open"

update_aerospace 999 0.22.1-Beta && fail "update:apps hid an AeroSpace that never quit"
upd_log_is "with an AeroSpace that never quits" "$upd_upgrade
$upd_as_quit"
grep -qxF 'update:apps: AeroSpace did not quit; close it and rerun' "$upd/err" \
  || fail "update:apps with an AeroSpace that never quits printed: $(cat "$upd/err")"

update_aerospace 2 0.22.1-Beta open && fail "update:apps hid a failed AeroSpace reopen"
upd_log_is "with a failed AeroSpace reopen" "$upd_upgrade
$upd_as_quit
$upd_as_open"
ok "update:apps restarts a stale AeroSpace"

# update:all runs every task past a failure, except a failed update:dotfiles,
# which stops it at once. A mise stub logs each run and fails the tasks named
# in ALL_FAIL, so nothing here updates anything. It lists the tasks in
# ALL_POST as the global tasks.
all=$tmp_home/update-all
mkdir -p "$all/stubs"
cat >"$all/stubs/mise" <<'EOF'
#!/bin/sh
if [ "$*" = "tasks ls --global --name-only" ]; then
  printf '%s\n' update:all $ALL_POST
  exit 0
fi
echo "$*" >>"$ALL_LOG"
for t in $ALL_FAIL; do [ "run $t" = "$*" ] && exit 1; done
exit 0
EOF
chmod +x "$all/stubs/mise"
all_run=$(yq -r '.tasks."update:all".run' config/mise/config.toml) || fail "update:all has no run text"
update_all() { # $1: the tasks whose run fails, $2: the post-update tasks
  : >"$all/log"
  (cd "$all" && PATH=$all/stubs:/usr/bin:/bin ALL_LOG=$all/log ALL_FAIL=$1 ALL_POST=${2:-} \
    /bin/sh -o errexit -c "$all_run" 2>"$all/err")
}
all_every='run update:dotfiles
run update:tools
run update:apps
run update:plugins
run update:unslop'
all_check() { # $1: the run, $2: the log it must have written, $3: its stderr
  [ "$(cat "$all/log")" = "$2" ] || fail "update:all $1 ran:
$(cat "$all/log")"
  [ "$(cat "$all/err")" = "$3" ] || fail "update:all $1 printed: $(cat "$all/err")"
}

update_all "" || fail "update:all with no failure exited nonzero"
all_check "with no failure" "$all_every" ""
update_all "update:apps" && fail "update:all hid a failed update:apps"
all_check "with a failed update:apps" "$all_every" "update:all: failed: update:apps"
update_all "update:tools update:unslop" && fail "update:all hid two failed tasks"
all_check "with two failed tasks" "$all_every" "update:all: failed: update:tools update:unslop"
update_all "update:dotfiles" && fail "update:all hid a failed update:dotfiles"
all_check "with a failed update:dotfiles" "run update:dotfiles" \
  "update:all: update:dotfiles failed; ran nothing else"
update_all "post-update:a" "post-update:a post-update:b" \
  && fail "update:all hid a failed post-update task"
all_check "with post-update tasks" "$all_every
run post-update:a
run post-update:b" "update:all: failed: post-update:a"
ok "update:all runs past a failure but stops on update:dotfiles"

# keychain-ca export runs for real against this Mac's keychains in a temp
# HOME. It reads public certificates and no secret. A personal Mac has no
# admin-trusted CA and a work Mac has some, so each branch asserts what that
# Mac should end with.
kca=$tmp_home/keychain-ca
kca_export() { # $1: HOME, $2: COLIMA_HOME or nothing for unset
  (unset COLIMA_HOME
   if [ -n "$2" ]; then export COLIMA_HOME="$2"; fi
   HOME=$1 sh bin/keychain-ca export >"$1/out" 2>"$1/err") \
    || fail "keychain-ca export: exited nonzero: $(cat "$1/err")"
}
kca_certs() { # $1: a PEM file; prints how many certificates it holds
  grep -c -- '-----BEGIN CERTIFICATE-----' "$1" || true
}
mkdir -p "$kca/home/colima"
kca_export "$kca/home" "$kca/home/colima"
kca_dir=$kca/home/.local/share/corporate-ca
[ -f "$kca_dir/extra.pem" ] || fail "keychain-ca export: wrote no extra.pem"
[ -f "$kca_dir/bundle.pem" ] || fail "keychain-ca export: wrote no bundle.pem"
/usr/bin/security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain \
  >"$kca/roots.pem" || fail "keychain-ca export: security could not list the system roots"
kca_roots=$(kca_certs "$kca/roots.pem")
kca_extra=$(kca_certs "$kca_dir/extra.pem")
[ "$(kca_certs "$kca_dir/bundle.pem")" -eq $((kca_roots + kca_extra)) ] \
  || fail "keychain-ca export: bundle.pem holds $(kca_certs "$kca_dir/bundle.pem") certificates, not $kca_roots system roots plus $kca_extra"
# The bundle must end with extra.pem byte for byte, or AWS reads other CAs.
[ "$(tail -c "$(wc -c <"$kca_dir/extra.pem")" "$kca_dir/bundle.pem" | shasum -a 256)" \
  = "$(shasum -a 256 <"$kca_dir/extra.pem")" ] || fail "keychain-ca export: bundle.pem does not end with extra.pem"
mkdir -p "$kca/split"
awk -v d="$kca/split" '/-----BEGIN CERTIFICATE-----/ { n++; f = d "/" n ".pem" } f { print > f } /-----END CERTIFICATE-----/ { close(f); f = "" }' \
  "$kca_dir/extra.pem"
for c in "$kca"/split/*.pem; do
  [ -f "$c" ] || continue
  /usr/bin/openssl x509 -noout -text -in "$c" | grep -q 'CA:TRUE' \
    || fail "keychain-ca export: extra.pem holds a certificate that is not a CA: $(/usr/bin/openssl x509 -noout -subject -in "$c")"
  /usr/bin/openssl x509 -noout -checkend 0 -in "$c" >/dev/null \
    || fail "keychain-ca export: extra.pem holds an expired certificate: $(/usr/bin/openssl x509 -noout -subject -in "$c")"
done
kca_override=$kca/home/colima/_lima/_config/override.yaml
if [ "$kca_extra" -gt 0 ]; then
  kca_files=$(yq -o json -I 0 '.caCerts.files' "$kca_override") \
    || fail "keychain-ca export: override.yaml is missing or does not parse"
  [ "$kca_files" = "[\"$kca_dir/extra.pem\"]" ] \
    || fail "keychain-ca export: override.yaml names $kca_files, not extra.pem's absolute path"
else
  [ ! -e "$kca_override" ] || fail "keychain-ca export: wrote override.yaml with no CA to name"
fi
grep -q 'restart' "$kca/home/out" && fail "keychain-ca export: asked for a restart with no VM: $(cat "$kca/home/out")"
# A COLIMA_HOME that does not exist yet is one Colima ignores, so the script
# must not create it.
kca_export "$kca/home" "$kca/missing"
[ ! -e "$kca/missing" ] || fail "keychain-ca export: created a missing COLIMA_HOME"
grep -q 'restart' "$kca/home/out" && fail "keychain-ca export: asked for a restart with no COLIMA_HOME: $(cat "$kca/home/out")"
# With a VM, a changed extra.pem asks for a restart and an unchanged one
# does not. A fresh HOME has no previous extra.pem, which counts as empty.
mkdir -p "$kca/vm/colima/default"
kca_export "$kca/vm" "$kca/vm/colima"
if [ "$kca_extra" -gt 0 ]; then
  grep -qx '.*colima restart.*' "$kca/vm/out" || fail "keychain-ca export: new CAs and a VM, but no restart line: $(cat "$kca/vm/out")"
else
  grep -q 'restart' "$kca/vm/out" && fail "keychain-ca export: no CA changed, but asked for a restart: $(cat "$kca/vm/out")"
fi
kca_export "$kca/vm" "$kca/vm/colima"
grep -q 'restart' "$kca/vm/out" && fail "keychain-ca export: asked for a restart on an unchanged keychain: $(cat "$kca/vm/out")"
ok "keychain-ca export ($kca_extra CAs)"

# keychain-ca jdk, through the work overlay's postinstall hook and ca:refresh,
# against fake JDK homes whose keytool is a stub. The stub logs each call as
# the JDK's name, the action and the alias, keeps the aliases in a file beside
# it, and refuses a call real keytool would not take the same way.
kj=$tmp_home/keychain-ca-jdk
mkdir -p "$kj/home/.local/share/corporate-ca" "$kj/split"
cat >"$kj/keytool" <<'STUB'
#!/bin/sh
home=$(cd "$(dirname "$0")/.." && pwd -P)
op= alias= file=
args=" $* "
while [ $# -gt 0 ]; do
  case $1 in
    -list|-importcert|-delete) op=${1#-} ;;
    -alias) alias=$2; shift ;;
    -file) file=$2; shift ;;
  esac
  shift
done
case $args in *" -cacerts "*) ;; *) echo "stub: not the JDK's cacerts: $args" >&2; exit 2 ;; esac
case $args in *" -storepass changeit "*) ;; *) echo "stub: no cacerts password: $args" >&2; exit 2 ;; esac
touch "$home/aliases"
case $op in
  list)
    echo "${home##*/} list" >>"$KT_LOG"
    echo "Your keystore contains some entries"
    echo "examplerootca [jdk], Nov 2, 2026, trustedCertEntry, "
    sed 's/$/, Nov 2, 2026, trustedCertEntry, /' "$home/aliases" ;;
  importcert)
    echo "${home##*/} import $alias" >>"$KT_LOG"
    [ -z "${KT_FAIL:-}" ] || exit 1
    case $args in *" -noprompt "*) ;; *) echo "stub: import would prompt" >&2; exit 2 ;; esac
    # Real keytool imports only a file's first certificate.
    [ "$(grep -c -- '-----BEGIN CERTIFICATE-----' "$file")" -eq 1 ] || { echo "stub: $file holds more than one certificate" >&2; exit 2; }
    grep -qxF "$alias" "$home/aliases" && { echo "stub: alias $alias exists" >&2; exit 2; }
    echo "$alias" >>"$home/aliases" ;;
  delete)
    echo "${home##*/} delete $alias" >>"$KT_LOG"
    grep -vxF "$alias" "$home/aliases" >"$home/aliases.new" || true
    mv "$home/aliases.new" "$home/aliases" ;;
  *) echo "stub: unexpected call: $args" >&2; exit 2 ;;
esac
STUB
chmod +x "$kj/keytool"
kj_jdk() { # $1: a fake JDK home to create
  mkdir -p "$1/bin"
  cp "$kj/keytool" "$1/bin/keytool"
}
kj_jdk "$kj/jdks/a"
# Two certificates every Mac has. Their aliases come from the DER's SHA-256,
# not from the fingerprint the script reads.
/usr/bin/security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain >"$kj/roots.pem"
awk -v d="$kj/split" '/-----BEGIN CERTIFICATE-----/ { n++; f = d "/" n ".pem" } n > 2 { exit } f { print > f } /-----END CERTIFICATE-----/ { close(f); f = "" }' \
  "$kj/roots.pem"
cat "$kj/split/1.pem" "$kj/split/2.pem" >"$kj/fixture.pem"
kj_alias() { printf 'keychain-ca-%s' "$(/usr/bin/openssl x509 -outform der -in "$1" | shasum -a 256 | cut -c1-16)"; }
kj_a1=$(kj_alias "$kj/split/1.pem")
kj_a2=$(kj_alias "$kj/split/2.pem")
kj_extra=$kj/home/.local/share/corporate-ca/extra.pem
cp "$kj/fixture.pem" "$kj_extra"

kj_hook=$(yq -r '.hooks.postinstall' config/mise/config.work.toml) || fail "keychain-ca jdk: the work overlay has no postinstall hook"
[ "$kj_hook" != null ] || fail "keychain-ca jdk: the work overlay has no postinstall hook"
kj_run() { # $1: the command text, $2: MISE_INSTALLED_TOOLS, then NAME=value pairs
  kj_text=$1 kj_tools=$2; shift 2
  : >"$kj/log"
  # A COLIMA_HOME from this Mac's env would send ca:refresh's export there.
  (cd "$kj/home" && env -u COLIMA_HOME HOME=$kj/home DOTFILES=$root KT_LOG=$kj/log MISE_INSTALLED_TOOLS="$kj_tools" "$@" \
    /bin/sh -o errexit -c "$kj_text" >"$kj/out" 2>"$kj/err")
}
kj_log_is() { # $1: the run, $2: the log it must have written
  [ "$(cat "$kj/log")" = "$2" ] || fail "keychain-ca jdk $1 called keytool as:
$(cat "$kj/log")
  expected:
$2"
}
kj_java="[{\"name\":\"node\",\"install_path\":\"$kj/jdks/none\"},{\"name\":\"java\",\"install_path\":\"$kj/jdks/a\"}]"

kj_run "$kj_hook" "$kj_java" || fail "keychain-ca jdk: first import exited nonzero: $(cat "$kj/err")"
kj_log_is "on a first install" "a list
a import $kj_a1
a import $kj_a2"
kj_run "$kj_hook" "$kj_java" || fail "keychain-ca jdk: rerun exited nonzero: $(cat "$kj/err")"
kj_log_is "on a rerun" "a list"
for kj_tools in '[]' "[{\"name\":\"node\",\"install_path\":\"$kj/jdks/a\"}]"; do
  kj_run "$kj_hook" "$kj_tools" || fail "keychain-ca jdk: $kj_tools exited nonzero: $(cat "$kj/err")"
  kj_log_is "with no java entry" ""
  [ "$(cat "$kj/out" "$kj/err" | wc -l | tr -d ' ')" -eq 1 ] \
    || fail "keychain-ca jdk with no java entry printed more or less than one line: $(cat "$kj/out" "$kj/err")"
done
# A CA that left the keychain leaves the JDK on the next run.
echo keychain-ca-0123456789abcdef >>"$kj/jdks/a/aliases"
kj_run "$kj_hook" "$kj_java" || fail "keychain-ca jdk: removal exited nonzero: $(cat "$kj/err")"
kj_log_is "with a rotated-out CA" "a list
a delete keychain-ca-0123456789abcdef"
# A failing hook only warns, so ca:refresh is what must see the failure.
kj_jdk "$kj/jdks/broken"
kj_run "$kj_hook" "[{\"name\":\"java\",\"install_path\":\"$kj/jdks/broken\"}]" KT_FAIL=1 \
  && fail "keychain-ca jdk: a failed keytool import exited 0"
# Every CA gone from the keychain leaves an empty extra.pem, and none of
# them may stay trusted.
: >"$kj_extra"
kj_run "$kj_hook" "$kj_java" || fail "keychain-ca jdk: empty extra.pem exited nonzero: $(cat "$kj/err")"
kj_log_is "with an empty extra.pem" "a list
a delete $kj_a1
a delete $kj_a2"
rm "$kj_extra"
kj_run "$kj_hook" "$kj_java" || fail "keychain-ca jdk: missing extra.pem exited nonzero: $(cat "$kj/err")"
kj_log_is "with no extra.pem" ""
[ "$(cat "$kj/out" "$kj/err" | wc -l | tr -d ' ')" -eq 1 ] \
  || fail "keychain-ca jdk with no extra.pem printed more or less than one line: $(cat "$kj/out" "$kj/err")"

# ca:refresh exports for real, then imports into each JDK mise installed
# once, though mise links each version under several names.
kj_refresh=$(yq -r '.tasks."ca:refresh".run' config/mise/config.work.toml) || fail "keychain-ca jdk: no ca:refresh"
[ "$kj_refresh" != null ] || fail "keychain-ca jdk: the work overlay has no ca:refresh"
kj_run "$kj_refresh" '' MISE_DATA_DIR="$kj/data" \
  || fail "ca:refresh with no mise JDK exited nonzero: $(cat "$kj/err")"
kj_log_is "from ca:refresh with no mise JDK" ""
kj_jdk "$kj/data/installs/java/b"
ln -s ./b "$kj/data/installs/java/latest"
kj_run "$kj_refresh" '' MISE_DATA_DIR="$kj/data" || fail "ca:refresh exited nonzero: $(cat "$kj/err")"
[ "$(grep -c '^b list$' "$kj/log")" -eq 1 ] || fail "ca:refresh did not list b's cacerts exactly once: $(cat "$kj/log")"
[ "$(grep -c '^b import keychain-ca-[0-9a-f]\{16\}$' "$kj/log")" -eq "$kca_extra" ] \
  || fail "ca:refresh did not import the $kca_extra CAs export found: $(cat "$kj/log")"
[ "$(wc -l <"$kj/log" | tr -d ' ')" -eq $((kca_extra + 1)) ] || fail "ca:refresh called keytool for more than b: $(cat "$kj/log")"
ok "keychain-ca jdk"

# setup-git and install.sh, run for real in a temp HOME. The forge CLIs,
# ssh-keygen and ssh-add are stubs that log their arguments, so nothing
# reaches GitHub, GitLab or the keychain. gh and glab keep what they were given
# in the case's state directory and answer from it, so a rerun sees what the
# first run did. setup-git's DOTFILES names a directory with no clone, so no
# remote is flipped. gh and glab sit apart from the others, because the
# installer must find them only where its brew installed them.
# The git section probes these homes, so the path is physical for the reason
# it gives there.
sg=$(cd "$tmp_home" && pwd -P)/setup-git
mkdir -p "$sg/stubs" "$sg/brew-tools"
cat >"$sg/brew-tools/gh" <<'EOF'
#!/bin/sh
echo "gh $*" >>"$SG_LOG"
case "$1 $2" in
  "auth status") [ -f "$SG_STATE/gh-login" ] ;;
  "auth login") : >"$SG_STATE/gh-login" ;;
  "ssh-key list") cat "$SG_STATE/gh-keys" 2>/dev/null || true ;;
  "ssh-key add") printf '%s %s\n' "$(cut -d' ' -f2 "$3")" "$5" >>"$SG_STATE/gh-keys" ;;
  "api meta") echo 'ssh-ed25519 AAAAstubhostkey' ;;
esac
EOF
# The installer never loads the overlay's [env], so each script must set glab's
# env itself. A call without it logs as such and fails the log comparison.
# SG_GLAB_ADD=taken fails the upload with GitLab's duplicate-key error, and
# SG_GLAB_ADD=fail with a 401.
cat >"$sg/brew-tools/glab" <<'EOF'
#!/bin/sh
if [ "${GLAB_CONFIG_DIR:-}" = "$HOME/.config/glab-cli" ] && [ "${GLAB_SEND_TELEMETRY:-}" = 0 ] \
  && [ "${GITLAB_HOST:-}" = gitlab.com ]; then
  echo "glab $*" >>"$SG_LOG"
else
  echo "glab without its env: $*" >>"$SG_LOG"
fi
case "$1 $2" in
  "config get") if [ -f "$SG_STATE/glab-login" ]; then echo stub-user; fi ;;
  "auth login") : >"$SG_STATE/glab-login" ;;
  "ssh-key list") cat "$SG_STATE/glab-keys" 2>/dev/null || true ;;
  "ssh-key add")
    case "${SG_GLAB_ADD:-}" in
      taken) echo 'ERROR: 400 {fingerprint_sha256: [has already been taken]}' >&2; exit 1 ;;
      fail) echo 'ERROR: 401 Unauthorized' >&2; exit 1 ;;
    esac
    printf 'stub\t%s\tauth_and_signing\n' "$(cut -d' ' -f1,2 "$3")" >>"$SG_STATE/glab-keys" ;;
esac
EOF
# No mkdir: the real ssh-keygen fails when the key's directory is missing.
cat >"$sg/stubs/ssh-keygen" <<'EOF'
#!/bin/sh
echo "ssh-keygen $*" >>"$SG_LOG"
while [ $# -gt 1 ]; do [ "$1" = -f ] && f=$2; shift; done
echo stub >"$f"
echo "ssh-ed25519 AAAAstub-$(basename "$f") stub" >"$f.pub"
EOF
printf '#!/bin/sh\necho "ssh-add $*" >>"$SG_LOG"\n' >"$sg/stubs/ssh-add"
chmod +x "$sg"/stubs/* "$sg"/brew-tools/*
# The installer's own stubs, kept off setup-git's PATH. sudo logs all but the
# keepalive's -n calls. sleep is short, so the keepalive loop ends a second
# after the installer does instead of a minute.
mkdir -p "$sg/install-stubs"
printf '#!/bin/sh\n[ "$1" = -n ] || echo "sudo $*" >>"$SG_LOG"\n' >"$sg/install-stubs/sudo"
printf '#!/bin/sh\nexec /bin/sleep 1\n' >"$sg/install-stubs/sleep"
# A run that reached Homebrew's installer logs its fetch and gets nothing,
# so no case can install Homebrew for real.
printf '#!/bin/sh\necho "curl $*" >>"$SG_LOG"\nexit 22\n' >"$sg/install-stubs/curl"
# Installed at ~/.local/bin/mise, where the installer looks. x runs the tool
# through to its stub, and anything else only logs. SG_ENV_LOG gets the
# three settings and aube's two switches each call ran under.
cat >"$sg/install-stubs/mise" <<'EOF'
#!/bin/sh
echo "mise $*" >>"$SG_LOG"
echo "track=${MISE_USE_VERSIONS_HOST_TRACK-unset} warn=${MISE_DISABLE_UPDATE_WARNING-unset} age=${MISE_MINIMUM_RELEASE_AGE-unset} aube=${AUBE_DISABLE_SPECULATIVE_TLS-unset} advisory=${AUBE_ADVISORY_CHECK-unset}" >>"$SG_ENV_LOG"
if [ "$1" = x ]; then
  while [ "$1" != -- ]; do shift; done
  shift
  exec "$@"
fi
EOF
# Copied into each fake clone, since the real export reads this Mac's
# keychain. It logs whether COLIMA_HOME already existed, since the export
# writes Lima's override only then. Kept off PATH, so a bare keychain-ca
# call fails here as it would on a real Mac.
mkdir -p "$sg/clone-stubs"
cat >"$sg/clone-stubs/keychain-ca" <<'EOF'
#!/bin/sh
state=missing
[ -d "${COLIMA_HOME:-/nonexistent}" ] && state=exists
echo "keychain-ca $* COLIMA_HOME=${COLIMA_HOME-unset} $state" >>"$SG_LOG"
EOF
# Copied to a case's workbrew/bin/brew or homebrew/bin/brew, and logged under
# that name. Either one installs into the case's Homebrew prefix, as
# Workbrew's brew does into /opt/homebrew.
cat >"$sg/brew-stub" <<EOF
#!/bin/sh
case "\$0" in */workbrew/bin/brew) name=workbrew ;; *) name=homebrew ;; esac
echo "\$name \$*" >>"\$SG_LOG"
case "\$*" in "install gh" | "install glab")
  prefix=\$(cd "\$(dirname "\$0")/../.." && pwd)/homebrew
  mkdir -p "\$prefix/bin"
  ln -s "$sg/brew-tools/\$2" "\$prefix/bin/\$2" ;;
esac
EOF
chmod +x "$sg"/install-stubs/* "$sg/brew-stub"

sg_case() { # $1: case name, $2: the env miserc names, or nothing for no miserc
  rm -rf "${sg:?}/$1"
  mkdir -p "$sg/$1/home" "$sg/$1/state"
  if [ -n "$2" ]; then
    mkdir -p "$sg/$1/home/.config/mise"
    printf 'env = ["%s"]\n' "$2" >"$sg/$1/home/.config/mise/miserc.toml"
  fi
}
sg_brews() { # $1: case name, then workbrew, homebrew or both: the brews that exist
  c=$sg/$1
  shift
  for b in "$@"; do
    mkdir -p "$c/$b/bin"
    cp "$sg/brew-stub" "$c/$b/bin/brew"
  done
}
sg_run() { # $1: case name, then NAME=value pairs and setup-git's arguments
  c=$sg/$1
  shift
  : >"$c/log"
  # env -i keeps the caller's DRY_RUN, GIT_* and XDG_* out of the run.
  (cd "$c" && env -i PATH="$sg/stubs:$sg/brew-tools:/usr/bin:/bin" HOME="$c/home" SG_LOG="$c/log" SG_STATE="$c/state" \
    DOTFILES="$c/no-clone" GIT_NAME='Test Person' "$@" </dev/null >"$c/out" 2>&1)
}
sg_install() { # $1: case name, then NAME=value pairs
  c=$sg/$1
  shift
  : >"$c/log"
  : >"$c/env-log"
  mkdir -p "$c/home/.local/bin" "$c/clone/.git" "$c/clone/.scratch/.git" "$c/clone/bin"
  cp "$sg/install-stubs/mise" "$c/home/.local/bin/mise"
  cp "$sg/clone-stubs/keychain-ca" "$c/clone/bin/keychain-ca"
  # The clone and the scratch clone already exist, so the installer clones
  # nothing. The Command Line Tools check reads the real /Library, and
  # smoke cannot run on a Mac without them. The brews are the case's, from
  # sg_brews, so this Mac's own brew, gh and glab stay out of it.
  (cd "$c" && env -i PATH="$sg/install-stubs:$sg/stubs:/usr/bin:/bin" HOME="$c/home" SG_LOG="$c/log" \
    SG_ENV_LOG="$c/env-log" SG_STATE="$c/state" DOTFILES="$c/clone" GIT_NAME='Test Person' GIT_PROFILES= \
    DOTFILES_WORKBREW_BREW="$c/workbrew/bin/brew" DOTFILES_HOMEBREW_BREW="$c/homebrew/bin/brew" "$@" \
    sh "$root/install.sh" </dev/null >"$c/out" 2>&1)
}
sg_install_tail() { # $1: case name, $2: work or personal; what every installer run ends with
  printf 'mise trust %s\n' "$sg/$1/clone/mise.toml" "$sg/$1/clone/mise.work.toml" \
    "$sg/$1/clone/mise.personal.toml" "$sg/$1/clone/config/mise/config.toml" \
    "$sg/$1/clone/config/mise/config.work.toml" "$sg/$1/clone/config/mise/config.personal.toml"
  if [ "$2" = work ]; then
    printf 'keychain-ca export COLIMA_HOME=%s exists\n' "$sg/$1/home/.local/share/colima"
  fi
  printf 'mise -C %s bootstrap --yes\nmise -C %s run setup-git\n' "$sg/$1/clone" "$sg/$1/clone"
}
# Every stub mise call, the first one included, ran under the manifest's
# settings, so none fell back to mise's defaults before bootstrap links them.
sg_install_age=$(yq -e -p toml -oy '.settings.minimum_release_age' config/mise/config.toml) \
  || fail "config/mise/config.toml has no minimum_release_age"
sg_install_env_ok() { # $1: case
  calls=$(grep -c '^mise ' "$sg/$1/log") || true
  [ "$calls" -gt 0 ] || fail "install.sh $1 never called mise"
  lines=$(grep -c '' "$sg/$1/env-log") || true
  other=$(grep -cvxF "track=false warn=1 age=$sg_install_age aube=1 advisory=unset" "$sg/$1/env-log") || true
  [ "$lines" = "$calls" ] && [ "$other" = 0 ] || fail "install.sh $1 called mise $calls times, under:
$(cat "$sg/$1/env-log")"
}
sg_snap() { # Every file in the case's HOME with its checksum.
  (cd "$sg/$1/home" && find . \( -type f -o -type l \) -exec cksum {} + | sort)
}
sg_file_is() { # $1: case, $2: file under HOME, $3: its expected content
  [ "$(cat "$sg/$1/home/$2" 2>/dev/null)" = "$3" ] \
    || fail "setup-git $1: ~/$2 is:
$(cat "$sg/$1/home/$2" 2>&1)"
}
sg_log_is() { # $1: case, $2: the log it must have written
  [ "$(cat "$sg/$1/log")" = "$2" ] || fail "case $1 logged:
$(cat "$sg/$1/log")"
}
# A rerun with the same input changes no file and sends only the reads.
sg_rerun_quiet() { # $1: case, then sg_run's arguments
  before=$(sg_snap "$1")
  sg_run "$@" sh "$root/bin/setup-git" || fail "setup-git $1 rerun exited nonzero: $(cat "$sg/$1/out")"
  [ "$(sg_snap "$1")" = "$before" ] || fail "setup-git $1 rerun changed files"
  glab_reads=
  if grep -qs '^env *=.*"work"' "$sg/$1/home/.config/mise/miserc.toml"; then
    glab_reads="glab config get user --host gitlab.com
glab ssh-key list --per-page 100
"
  fi
  sg_log_is "$1" "gh auth status
gh ssh-key list
gh ssh-key list
${glab_reads}gh config set git_protocol ssh"
}
sg_host=$(hostname)
sg_note='the work Mac signs with ~/.ssh/id_ed25519_gitlab.pub. Edit [user] by hand.'

# A personal Mac, fresh: the GitHub key everywhere and no GitLab anything.
sg_case personal-fresh personal
h=$sg/personal-fresh/home
set -- personal-fresh GIT_EMAIL=personal@example.com GIT_PROFILES='~/Work=work@example.com'
before=$(sg_snap personal-fresh)
sg_run "$@" sh "$root/bin/setup-git" --dry-run || fail "setup-git personal-fresh --dry-run exited nonzero: $(cat "$sg/personal-fresh/out")"
[ "$(sg_snap personal-fresh)" = "$before" ] || fail "setup-git personal-fresh --dry-run changed files"
sg_log_is personal-fresh "gh auth status"
grep -qxF "+ write $h/.gitconfig-local" "$sg/personal-fresh/out" \
  || fail "setup-git personal-fresh --dry-run did not print the local file: $(cat "$sg/personal-fresh/out")"
sg_run "$@" sh "$root/bin/setup-git" || fail "setup-git personal-fresh exited nonzero: $(cat "$sg/personal-fresh/out")"
sg_log_is personal-fresh "gh auth status
gh auth login -w -p ssh --skip-ssh-key -s admin:public_key,admin:ssh_signing_key
ssh-keygen -t ed25519 -C personal@example.com -f $h/.ssh/id_ed25519_github
ssh-add --apple-use-keychain $h/.ssh/id_ed25519_github
gh ssh-key list
gh ssh-key add $h/.ssh/id_ed25519_github.pub --type authentication --title $sg_host
gh ssh-key list
gh ssh-key add $h/.ssh/id_ed25519_github.pub --type signing --title $sg_host
gh config set git_protocol ssh
gh api meta --jq .ssh_keys[]"
sg_file_is personal-fresh .gitconfig-local "[user]
	name = Test Person
	email = personal@example.com
	signingkey = $h/.ssh/id_ed25519_github.pub
[commit]
	gpgsign = true

[includeIf \"gitdir/i:~/Work/\"]
	path = ~/.gitconfig-work"
sg_file_is personal-fresh .gitconfig-work "[user]
	email = work@example.com
	signingkey = $h/.ssh/id_ed25519_github.pub"
[ -e "$h/.ssh/id_ed25519_gitlab" ] && fail "setup-git personal-fresh made a GitLab key"
sg_rerun_quiet "$@"
grep -qF "$sg_note" "$sg/personal-fresh/out" && fail "setup-git personal-fresh printed the work Mac note"
ok "setup-git, a fresh personal Mac"

# The work Mac, fresh: the default identity signs with the GitLab key, and each
# profile with the key it names, GitHub when it names none.
sg_case work-fresh work
h=$sg/work-fresh/home
set -- work-fresh GIT_EMAIL=work@example.com GIT_PROFILES='~/Work=w@example.com=gitlab, ~/Personal=p@example.com'
sg_run "$@" sh "$root/bin/setup-git" || fail "setup-git work-fresh exited nonzero: $(cat "$sg/work-fresh/out")"
sg_log_is work-fresh "gh auth status
gh auth login -w -p ssh --skip-ssh-key -s admin:public_key,admin:ssh_signing_key
ssh-keygen -t ed25519 -C work@example.com -f $h/.ssh/id_ed25519_github
ssh-add --apple-use-keychain $h/.ssh/id_ed25519_github
gh ssh-key list
gh ssh-key add $h/.ssh/id_ed25519_github.pub --type authentication --title $sg_host
gh ssh-key list
gh ssh-key add $h/.ssh/id_ed25519_github.pub --type signing --title $sg_host
glab config get user --host gitlab.com
glab auth login --hostname gitlab.com --web -g ssh
ssh-keygen -t ed25519 -C work@example.com -f $h/.ssh/id_ed25519_gitlab
ssh-add --apple-use-keychain $h/.ssh/id_ed25519_gitlab
glab ssh-key list --per-page 100
glab ssh-key add $h/.ssh/id_ed25519_gitlab.pub --title $sg_host --usage-type auth_and_signing
gh config set git_protocol ssh
gh api meta --jq .ssh_keys[]"
sg_file_is work-fresh .gitconfig-local "[user]
	name = Test Person
	email = work@example.com
	signingkey = $h/.ssh/id_ed25519_gitlab.pub
[commit]
	gpgsign = true

[includeIf \"gitdir/i:~/Work/\"]
	path = ~/.gitconfig-work
[includeIf \"gitdir/i:~/Personal/\"]
	path = ~/.gitconfig-personal"
sg_file_is work-fresh .gitconfig-work "[user]
	email = w@example.com
	signingkey = $h/.ssh/id_ed25519_gitlab.pub"
sg_file_is work-fresh .gitconfig-personal "[user]
	email = p@example.com
	signingkey = $h/.ssh/id_ed25519_github.pub"
grep -qF "$sg_note" "$sg/work-fresh/out" && fail "setup-git work-fresh printed the note over the file it just wrote"
sg_rerun_quiet "$@"
grep -qF "$sg_note" "$sg/work-fresh/out" && fail "setup-git work-fresh printed the note on a rerun"
ok "setup-git, the work Mac fresh, with profiles"

# Refusals stop before any login, key or file. The first entry in the second
# case is valid, so a check that ran entry by entry would write its file.
for refusal in \
  ':~/W=w@example.com=gitlab' \
  'personal:~/W=w@example.com=gitlab' \
  'work:~/Ok=o@example.com,~/W=w@example.com=bitbucket' \
  'work:~/W=w@example.com=github=x' \
  'work:~/W='
do
  sg_case refusal "${refusal%%:*}"
  profiles=${refusal#*:}
  before=$(sg_snap refusal)
  sg_run refusal GIT_EMAIL=e@example.com GIT_PROFILES="$profiles" sh "$root/bin/setup-git" \
    && fail "setup-git accepted '$profiles'"
  bad=${profiles##*,}
  grep -qF "profile '$bad'" "$sg/refusal/out" || fail "setup-git refused '$profiles' without naming '$bad': $(cat "$sg/refusal/out")"
  [ "$(sg_snap refusal)" = "$before" ] || fail "setup-git wrote files before refusing '$profiles'"
  sg_log_is refusal ""
done
ok "setup-git refusals"

# The work Mac already set up, as this repo's own Mac was: a personal [user], no
# includes, and a profile file written by hand. setup-git appends the missing
# includes, writes the missing profile file, keeps the rest byte for byte and
# leaves [user] to the note.
sg_case existing work
h=$sg/existing/home
sg_local="[user]
	name = Test Person
	email = personal@example.com
	signingkey = ~/.ssh/id_ed25519_github.pub
[commit]
	gpgsign = true"
printf '%s\n' "$sg_local" >"$h/.gitconfig-local"
printf '[user]\n\temail = old@example.com\n' >"$h/.gitconfig-work"
set -- existing GIT_EMAIL=work@example.com GIT_PROFILES='~/projects/iamstuba=personal@example.com=github,~/Work=w@example.com=gitlab'
before=$(sg_snap existing)
sg_run "$@" sh "$root/bin/setup-git" --dry-run || fail "setup-git existing --dry-run exited nonzero: $(cat "$sg/existing/out")"
[ "$(sg_snap existing)" = "$before" ] || fail "setup-git existing --dry-run changed files"
sg_log_is existing "gh auth status
glab config get user --host gitlab.com"
for want in "+ append $h/.gitconfig-local" '    [includeIf "gitdir/i:~/projects/iamstuba/"]' "+ write $h/.gitconfig-iamstuba"; do
  grep -qxF -- "$want" "$sg/existing/out" || fail "setup-git existing --dry-run did not print '$want': $(cat "$sg/existing/out")"
done
sg_run "$@" sh "$root/bin/setup-git" || fail "setup-git existing exited nonzero: $(cat "$sg/existing/out")"
sg_file_is existing .gitconfig-local "$sg_local

[includeIf \"gitdir/i:~/projects/iamstuba/\"]
	path = ~/.gitconfig-iamstuba

[includeIf \"gitdir/i:~/Work/\"]
	path = ~/.gitconfig-work"
sg_file_is existing .gitconfig-iamstuba "[user]
	email = personal@example.com
	signingkey = $h/.ssh/id_ed25519_github.pub"
sg_file_is existing .gitconfig-work "[user]
	email = old@example.com"
grep -qxF "setup-git: ~/.gitconfig-local signs with ~/.ssh/id_ed25519_github.pub; $sg_note" "$sg/existing/out" \
  || fail "setup-git existing printed no note: $(cat "$sg/existing/out")"
sg_rerun_quiet "$@"
grep -qF "$sg_note" "$sg/existing/out" || fail "setup-git existing dropped the note on a rerun"
# The owner's hand edit, after which the note stops.
sed 's|id_ed25519_github.pub$|id_ed25519_gitlab.pub|; s|personal@example.com$|work@example.com|' \
  "$h/.gitconfig-local" >"$sg/existing/edited" && mv "$sg/existing/edited" "$h/.gitconfig-local"
sg_rerun_quiet "$@"
grep -qF "$sg_note" "$sg/existing/out" && fail "setup-git existing printed the note after the hand edit"
# git signs with the private half too, so naming it is no reason for the note.
sed "s|~/.ssh/id_ed25519_gitlab.pub\$|$h/.ssh/id_ed25519_gitlab|" \
  "$h/.gitconfig-local" >"$sg/existing/edited" && mv "$sg/existing/edited" "$h/.gitconfig-local"
grep -qxF "	signingkey = $h/.ssh/id_ed25519_gitlab" "$h/.gitconfig-local" || fail "setup-git existing: the second hand edit missed"
sg_rerun_quiet "$@"
grep -qF "$sg_note" "$sg/existing/out" && fail "setup-git existing printed the note for the private key path"
ok "setup-git, the work Mac already set up"

# Every refused upload stops setup-git before it writes the identity, a
# duplicate included. The list check reads the whole account, so a duplicate
# can only be this key on another account.
for refusal in 'taken:has already been taken' 'fail:401 Unauthorized'; do
  sg_case upload work
  sg_run upload GIT_EMAIL=work@example.com GIT_PROFILES= SG_GLAB_ADD="${refusal%%:*}" sh "$root/bin/setup-git" \
    && fail "setup-git passed a GitLab upload refused with '${refusal#*:}'"
  grep -qxF "glab ssh-key add $sg/upload/home/.ssh/id_ed25519_gitlab.pub --title $sg_host --usage-type auth_and_signing" \
    "$sg/upload/log" || fail "setup-git never tried the GitLab upload: $(cat "$sg/upload/log")"
  grep -qF "${refusal#*:}" "$sg/upload/out" || fail "setup-git hid GitLab's refusal: $(cat "$sg/upload/out")"
  [ -e "$sg/upload/home/.gitconfig-local" ] && fail "setup-git wrote ~/.gitconfig-local after a refused GitLab upload"
done
ok "setup-git, a refused GitLab upload"

# The commit-msg hook in config/git/config, through a real commit in a repo
# whose own hooksPath is husky's, so both hooks must run.
cm=$(mktemp -d)
mkdir -p "$cm/home/.config" "$cm/repo/.husky"
ln -s "$root/config/git" "$cm/home/.config/git"
printf '[include]\n\tpath = %s\n[user]\n\tname = t\n\temail = t@example.com\n[commit]\n\tgpgsign = false\n' \
  "$root/config/git/config" >"$cm/gitconfig"
printf '#!/bin/sh\necho husky >>"%s"\n' "$cm/husky-log" >"$cm/repo/.husky/commit-msg"
chmod +x "$cm/repo/.husky/commit-msg"
cm_git() { HOME="$cm/home" GIT_CONFIG_GLOBAL="$cm/gitconfig" git -C "$cm/repo" "$@"; }
cm_git init -q
cm_git config core.hooksPath .husky
cm_git commit -q --allow-empty -m 'subject
no blank line' 2>"$cm/err" && fail "commit-msg let a second line that isn't blank through"
grep -qF 'leave line 2 blank' "$cm/err" || fail "commit-msg refused without its reason: $(cat "$cm/err")"
cm_git commit -q --allow-empty -m 'subject

body' || fail "commit-msg refused a blank second line"
cm_git commit -q --allow-empty -m 'one line' || fail "commit-msg refused a one-line message"
printf 'subject\n# ------------------------ >8 ------------------------\ndiff --git a/x b/x\n' >"$cm/verbose"
sh "$root/config/git/check-commit-msg" "$cm/verbose" || fail "commit-msg read the commit.verbose diff as the message"
[ "$(grep -c husky "$cm/husky-log")" = 3 ] || fail "the repo's own commit-msg hook did not run beside it"
rm -rf "$cm"
ok "commit-msg hook"

# The installer through to its last step, against the stub mise. A personal
# Mac with only Homebrew's brew installs gh through it, never calls glab and
# gets no GitLab key.
sg_case install-personal ""
sg_brews install-personal homebrew
h=$sg/install-personal/home
sg_install install-personal DOTFILES_WORK=0 GIT_EMAIL=personal@example.com \
  || fail "install.sh personal exited nonzero: $(cat "$sg/install-personal/out")"
sg_log_is install-personal "sudo -v
homebrew install gh
gh auth status
gh auth login -w -p ssh --skip-ssh-key -s admin:public_key,admin:ssh_signing_key
ssh-keygen -t ed25519 -C personal@example.com -f $h/.ssh/id_ed25519_github
ssh-add --apple-use-keychain $h/.ssh/id_ed25519_github
$(sg_install_tail install-personal personal)"
[ -e "$h/.ssh/id_ed25519_gitlab" ] && fail "install.sh personal made a GitLab key"
[ -e "$h/.local/share/colima" ] && fail "install.sh personal made ~/.local/share/colima"
sg_file_is install-personal .config/mise/miserc.toml 'env = ["personal"]'
sg_install_env_ok install-personal
ok "install.sh, a personal Mac"

# The work Mac, fresh: the GitLab login right after the work question, the
# GitLab key right after the GitHub key, then setup-git uploads it. Both brews
# exist, and gh and glab come from Workbrew's. A rerun of both asks for nothing,
# sends nothing and installs nothing.
sg_case install-work ""
sg_brews install-work workbrew homebrew
h=$sg/install-work/home
sg_install install-work DOTFILES_WORK=1 GIT_EMAIL=work@example.com \
  || fail "install.sh work exited nonzero: $(cat "$sg/install-work/out")"
sg_log_is install-work "sudo -v
workbrew install gh
gh auth status
gh auth login -w -p ssh --skip-ssh-key -s admin:public_key,admin:ssh_signing_key
workbrew install glab
glab config get user --host gitlab.com
glab auth login --hostname gitlab.com --web -g ssh
ssh-keygen -t ed25519 -C work@example.com -f $h/.ssh/id_ed25519_github
ssh-add --apple-use-keychain $h/.ssh/id_ed25519_github
ssh-keygen -t ed25519 -C work@example.com -f $h/.ssh/id_ed25519_gitlab
ssh-add --apple-use-keychain $h/.ssh/id_ed25519_gitlab
$(sg_install_tail install-work work)"
sg_file_is install-work .config/mise/miserc.toml 'env = ["work"]'
sg_install_env_ok install-work
[ -d "$h/.local/share/colima" ] || fail "install.sh work made no ~/.local/share/colima"
# What the stub mise's `run setup-git` stands for.
set -- install-work GIT_EMAIL=work@example.com GIT_PROFILES=
sg_run "$@" sh "$root/bin/setup-git" || fail "setup-git install-work exited nonzero: $(cat "$sg/install-work/out")"
sg_log_is install-work "gh auth status
gh ssh-key list
gh ssh-key add $h/.ssh/id_ed25519_github.pub --type authentication --title $sg_host
gh ssh-key list
gh ssh-key add $h/.ssh/id_ed25519_github.pub --type signing --title $sg_host
glab config get user --host gitlab.com
glab ssh-key list --per-page 100
glab ssh-key add $h/.ssh/id_ed25519_gitlab.pub --title $sg_host --usage-type auth_and_signing
gh config set git_protocol ssh
gh api meta --jq .ssh_keys[]"
grep -qxF "	signingkey = $h/.ssh/id_ed25519_gitlab.pub" "$h/.gitconfig-local" \
  || fail "setup-git install-work: ~/.gitconfig-local does not sign with the GitLab key"
# The rerun names no env and has no terminal, so only miserc can answer.
before=$(sg_snap install-work)
sg_install install-work GIT_EMAIL=work@example.com \
  || fail "install.sh work rerun exited nonzero: $(cat "$sg/install-work/out")"
sg_log_is install-work "sudo -v
gh auth status
glab config get user --host gitlab.com
$(sg_install_tail install-work work)"
[ "$(sg_snap install-work)" = "$before" ] || fail "install.sh work rerun changed files"
[ -d "$h/.local/share/colima" ] || fail "install.sh work rerun removed ~/.local/share/colima"
sg_rerun_quiet "$@"
grep -qF "$sg_note" "$sg/install-work/out" && fail "setup-git install-work printed the note on a rerun"
ok "install.sh and setup-git, the work Mac"

# miserc is the one answer to which Mac this is. DOTFILES_WORK only seeds it,
# so one that contradicts it, a miserc env naming neither or both, or a DOTFILES_WORK
# that is neither 1 nor 0 stops the installer before the password prompt.
for conflict in \
  'personal:DOTFILES_WORK=1:DOTFILES_WORK=1, but' \
  'work:DOTFILES_WORK=0:DOTFILES_WORK=0, but' \
  'other:DOTFILES_WORK=1:sets env to neither work nor personal' \
  'work", "personal:DOTFILES_WORK=1:names both work and personal' \
  ':DOTFILES_WORK=yes:DOTFILES_WORK must be 1 or 0'
do
  miserc_env=${conflict%%:*} rest=${conflict#*:}
  sg_case install-conflict "$miserc_env"
  before=$(sg_snap install-conflict)
  sg_install install-conflict "${rest%%:*}" GIT_EMAIL=e@example.com \
    && fail "install.sh ran with miserc env '$miserc_env' and ${rest%%:*}"
  grep -qF "${rest#*:}" "$sg/install-conflict/out" \
    || fail "install.sh stopped without saying '${rest#*:}': $(cat "$sg/install-conflict/out")"
  sg_log_is install-conflict ""
  # sg_install adds the stub mise, which is the case's own file, not the installer's.
  [ "$(sg_snap install-conflict | grep -v '/.local/bin/mise$')" = "$before" ] \
    || fail "install.sh changed files before stopping on miserc env '$miserc_env' and ${rest%%:*}"
done
ok "install.sh, miserc decides the env"

# Both brews missing on the personal run, and only Workbrew's on the work run,
# so only the personal one prints Homebrew's installer. A dry run never
# calls the stub.
dry_brew=$tmp_home/dry-brew
mkdir -p "$dry_brew/workbrew/bin"
printf '#!/bin/sh\nexit 1\n' >"$dry_brew/workbrew/bin/brew"
chmod +x "$dry_brew/workbrew/bin/brew"
dry_installer='+ NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
out=$(HOME=$tmp_home DOTFILES=$root DOTFILES_WORK=0 GIT_NAME=Test GIT_EMAIL=test@example.com GIT_PROFILES= \
  DOTFILES_WORKBREW_BREW="$dry_brew/missing/workbrew" DOTFILES_HOMEBREW_BREW="$dry_brew/homebrew/bin/brew" \
  sh install.sh --dry-run) || fail "install.sh --dry-run"
for want in "$dry_installer" "+ (brew is $dry_brew/homebrew/bin/brew)" "+ $dry_brew/homebrew/bin/brew install gh"; do
  echo "$out" | grep -qxF -- "$want" || fail "install: a dry run with no brew did not print '$want': $out"
done
# install.sh copies bin/brew-packages's brew pick, so the two installer lines
# must not drift apart.
[ "$(grep -h '^ *installer=' install.sh | sed 's/^ *//')" = "$(grep -h '^ *installer=' bin/brew-packages | sed 's/^ *//')" ] \
  || fail "install: install.sh and bin/brew-packages run different Homebrew installers"
echo "$out" | grep -q 'ssh-keygen' || fail "install: key generation missing"
echo "$out" | grep -q 'bootstrap --yes' || fail "install: bootstrap command missing"
echo "$out" | grep -q 'run setup-git' || fail "install: setup-git command missing"
echo "$out" | grep -q 'env = \["work"\]' && fail "install: wrote the work overlay on a personal answer"
echo "$out" | grep -q 'env = \["personal"\]' || fail "install: personal answer did not write miserc.toml"
echo "$out" | grep -qE 'glab|gitlab' && fail "install: a personal dry run names glab or the GitLab key"
echo "$out" | grep -qE 'keychain-ca|colima' && fail "install: a personal dry run exports the keychain's CAs or makes COLIMA_HOME"
out=$(HOME=$tmp_home DOTFILES=$root DOTFILES_WORK=1 GIT_NAME=Test GIT_EMAIL=test@example.com GIT_PROFILES= \
  DOTFILES_WORKBREW_BREW="$dry_brew/workbrew/bin/brew" DOTFILES_HOMEBREW_BREW="$dry_brew/homebrew/bin/brew" \
  sh install.sh --dry-run 2>&1) || fail "install.sh --dry-run (work)"
for want in "+ (brew is $dry_brew/workbrew/bin/brew)" "+ $dry_brew/workbrew/bin/brew install gh" \
  "+ $dry_brew/workbrew/bin/brew install glab"; do
  echo "$out" | grep -qxF -- "$want" || fail "install: a dry run with Workbrew's brew did not print '$want': $out"
done
echo "$out" | grep -qF 'Homebrew/install' && fail "install: a dry run with Workbrew's brew printed Homebrew's installer"
hint='mise x claude -- claude'
echo "$out" | grep -qF -- "$hint" && fail "install: a clean dry run printed the failure hint"
# An empty DOTFILES_WORK with no terminal to ask forces a failure.
if fail_out=$(HOME=$tmp_home DOTFILES=$root DOTFILES_WORK= GIT_NAME=Test GIT_EMAIL=test@example.com GIT_PROFILES= \
  sh install.sh --dry-run 2>&1 </dev/null); then
  fail "install: a failed run exited 0"
fi
echo "$fail_out" | grep -qF -- "~/.local/bin/$hint" || fail "install: a failed run printed no mise claude hint"
echo "$out" | grep -q 'env = \["work"\]' || fail "install: work answer did not write miserc.toml"
echo "$out" | grep -qF 'glab auth login --hostname gitlab.com --web -g ssh' || fail "install: work dry run prints no GitLab login"
echo "$out" | grep -qF "ssh-keygen -t ed25519 -C test@example.com -f $tmp_home/.ssh/id_ed25519_gitlab" \
  || fail "install: work dry run prints no GitLab key"
echo "$out" | grep -q 'env = \["personal"\]' && fail "install: wrote the personal overlay on a work answer"
echo "$out" | grep -qxF "+ mkdir -p $tmp_home/.local/share/colima" || fail "install: work dry run makes no COLIMA_HOME"
echo "$out" | grep -qxF "+ env COLIMA_HOME=$tmp_home/.local/share/colima sh $root/bin/keychain-ca export" \
  || fail "install: work dry run prints no keychain-ca export"
# The zsh probe below grants the same trust to its own temp HOME, so without
# this the probe would stay green while a bootstrapped Mac went back to mise
# warning on every shell start. Only the work answer reaches this far.
for f in mise.toml mise.work.toml mise.personal.toml config/mise/config.toml config/mise/config.work.toml \
         config/mise/config.personal.toml; do
  echo "$out" | grep -q "mise trust $root/$f" || fail "install: no mise trust for $f"
done
sh install.sh --bogus >/dev/null 2>&1 && fail "install: unknown argument accepted"
ok "install.sh --dry-run"

# The shell, started for real. Grepping a config file for the line that was
# supposed to set something proves a string is present; `setopt` in a loaded
# shell proves the option is on.
if command -v zsh >/dev/null 2>&1; then
  zsh_home=$(mktemp -d)
  zsh_err=$(mktemp)
  trap 'rm -rf "$tmp_home" "$zsh_home" "$zsh_err"' EXIT
  mkdir -p "$zsh_home/.config"
  # Exactly what bootstrap links, so .zshenv resolves DOTFILES through a symlink.
  ln -s "$root/home/.zshenv" "$zsh_home/.zshenv"
  ln -s "$root/config/zsh" "$zsh_home/.config/zsh"

  # And what bootstrap trusts. .zshrc activates mise, the suite runs from the
  # repo root, and an untrusted config there costs three stderr lines that the
  # rule below fails on: the named trust warning, plus one `migrate: error
  # parsing config file` per mise invocation, which is the same cause and not
  # a second one. install.sh runs mise trust against the real HOME, so granting
  # it here is the probe matching a bootstrapped Mac rather than filtering mise
  # out of the stderr rule.
  #
  # Trust is the one thing this probe writes, and MISE_STATE_DIR outranks both
  # HOME and an inherited XDG_STATE_HOME, so it is pinned into the temp HOME
  # rather than left to whoever ran `mise run check`.
  mise_state=$zsh_home/.local/state/mise
  if command -v mise >/dev/null 2>&1; then
    # Recorded per directory and it does not cascade, so this covers the repo
    # root and nothing under it. install.sh names the two configs in
    # config/mise as well; this HOME links neither, so the probe never loads
    # them. Captured because mise reports success on stderr too.
    trust_out=$(HOME=$zsh_home MISE_STATE_DIR=$mise_state MISE_CEILING_PATHS=$mise_ceiling \
      mise trust "$root/mise.toml" 2>&1) \
      || fail "mise trust failed against the probe's HOME: $trust_out"
  fi

  # ZDOTDIR points into tracked space, so a shell that writes under it dirties
  # the working tree. Compared before against after rather than required
  # empty, so the check still means something with work in progress.
  before=$(git -C "$root" status --porcelain 2>/dev/null || true)

  # ZDOTDIR is unset for the probe. A shell inherits it from whoever runs
  # `mise run check`, and zsh reads $ZDOTDIR/.zshenv in preference to
  # $HOME/.zshenv, so leaving it set tests the caller's install, not this one.
  # MISE_STATE_DIR is pinned for the same reason: the mise this shell activates
  # has to read the trust granted above and not the caller's. The ceiling stops
  # it finding the caller's global config by searching the clone's parents.
  #
  # The caller's mise tool directories and shims come off PATH for the same
  # reason. This shell's mise reads no config that names those tools, so a shim
  # found on PATH errors on stderr the moment .zshrc runs it.
  #
  # The output is cut into labelled sections, so an alias cannot satisfy an
  # assertion meant for a key binding.
  mise_data=${MISE_DATA_DIR:-$HOME/.local/share/mise}
  probe_path=$(printf '%s\n' "$PATH" | tr : '\n' | grep -v "^$mise_data/" | paste -sd : -)
  out=$(unset ZDOTDIR; PATH=$probe_path HOME=$zsh_home MISE_STATE_DIR=$mise_state MISE_CEILING_PATHS=$mise_ceiling zsh -i -c '
    echo "### env";       printenv
    echo "### histfile";  echo "HISTFILE=$HISTFILE"
    # Physical, because ZDOTDIR reaches the repo through a symlink and the
    # literal path looks like it is under $HOME either way.
    echo "HISTDIR=$(cd ${HISTFILE:h} && pwd -P)"
    echo "### path";      print -l $path
    echo "### setopt";    setopt
    echo "### bindkey";   bindkey
    echo "### widgets";   zle -l
    # Resolved the way .zshrc resolves it, so this tracks the config rather
    # than assuming every terminal sends the same sequence for Delete.
    echo "### delkey";    bindkey -- "${terminfo[kdch1]:-^[[3~}"
    echo "### alias";     alias
    echo "### functions"; functions +
  ' 2>"$zsh_err") || fail "interactive zsh exited non-zero"
  if [ -s "$zsh_err" ]; then
    cat "$zsh_err" >&2
    fail "interactive zsh wrote to stderr; a guard is missing"
  fi

  after=$(git -C "$root" status --porcelain 2>/dev/null || true)
  [ "$before" = "$after" ] || fail "a shell load changed the working tree"

  # One labelled block of the probe output. printf, not echo: the lpath alias
  # body contains a literal backslash-n, and echo turns it into a real newline
  # and splits the line in two.
  section() {
    printf '%s\n' "$out" | awk -v want="### $1" '$0 == want { f = 1; next } /^### / { f = 0 } f'
  }
  want() {  # section-name pattern message
    section "$1" | grep -q -- "$2" || fail "shell: $3"
  }
  deny() {
    section "$1" | grep -q -- "$2" && fail "shell: $3"
    return 0
  }

  for var in XDG_CONFIG_HOME ZDOTDIR EDITOR GIT_EDITOR RIPGREP_CONFIG_PATH \
             EZA_CONFIG_DIR BAT_THEME; do
    want env "^$var=" "$var is not exported"
  done
  # aube's switches come from .zshenv alone, which says why. Scripts and apps
  # start zsh without -i, so mise is not activated there. The shell runs under
  # env -i, so nothing the caller exported can pass this.
  aube_all=$(env -i HOME="$zsh_home" PATH=/usr/bin:/bin zsh -c 'printenv' 2>&1) \
    || fail "shell: a non-interactive zsh exited non-zero: $aube_all"
  aube_env=$(printf '%s\n' "$aube_all" | grep '^AUBE_') || true
  [ "$aube_env" = AUBE_DISABLE_SPECULATIVE_TLS=1 ] \
    || fail "shell: a non-interactive zsh has aube env '$aube_env', not AUBE_DISABLE_SPECULATIVE_TLS=1 alone"
  want path "^$root/bin$" "\$DOTFILES/bin is not on PATH"
  want path "^$zsh_home/.local/bin$" "~/.local/bin is not on PATH"

  deny histfile "^HISTDIR=$root" "HISTFILE resolves into the repo"
  want histfile "^HISTFILE=$zsh_home/" "HISTFILE is not under \$HOME"
  # The compdump is the other half of the same trap, reached through the symlink.
  for stray in .zsh_history .zcompdump; do
    [ -e "$root/config/zsh/$stray" ] && fail "shell: a load left $stray in tracked space"
  done

  for opt in sharehistory extendedhistory histignorealldups histignorespace \
             histreduceblanks interactivecomments extendedglob nolistbeep; do
    want setopt "^$opt$" "$opt is not set"
  done
  deny setopt '^incappendhistory$' "INC_APPEND_HISTORY is on alongside SHARE_HISTORY"

  # Anchored on the binding, not the widget name. `functions +` lists
  # edit-command-line whether or not anything is bound to it, so an unanchored
  # grep passed with the bindkey line deleted.
  want bindkey '^"\^G" edit-command-line$' "Ctrl-G is not bound"
  # Proves .zshrc still carries the line, and nothing more. zsh binds a key to
  # a widget that does not exist without complaint, so this can pass with the
  # plugin gone. The widget assertions below are what cover that.
  want bindkey '^"\^@" autosuggest-accept$' "Ctrl-Space is not bound"
  want bindkey '^"\^\[\[1;5C" forward-word$' "Ctrl-right is not bound"
  want bindkey '^"\^\[\[1;5D" backward-word$' "Ctrl-left is not bound"
  want delkey 'delete-char' "the delete key is not bound"

  # The three brew plugins, each proved by something it defines rather than by
  # a binding pointing at it. No guard: a brew phase that failed partway is the
  # fresh-Mac state this is here to catch, so absence has to fail.
  want widgets '^autosuggest-accept ' "zsh-autosuggestions did not load"
  want widgets '^fzf-tab-complete$' "fzf-tab did not load"
  # Syntax highlighting names no widget of its own; it wraps the ones already
  # bound. _zsh_highlight is the entry point its README tells integrators to use.
  want functions '^_zsh_highlight$' "zsh-syntax-highlighting did not load"

  for name in gs gss gwip gll lg ll reload! cleanup lpath co cs ch; do
    want alias "^$name=" "alias $name is missing"
  done
  want alias "^ll=.*--all" "ll no longer lists hidden files"
  want alias 'grep -qe "--wip--"' "gunwip still passes its pattern as an option"

  cursor_args=$(PATH=/usr/bin:/bin zsh -fc '
    source config/zsh/aliases.zsh
    (( ! $+aliases[ca] && ! $+aliases[cn] )) || exit 1
    hash cursor-agent=/bin/echo
    source config/zsh/aliases.zsh
    eval "ca --plan && cn --resume"
  ') || fail "shell: Cursor aliases must load only when cursor-agent is available"
  [ "$cursor_args" = '--model gpt-6.3-astra[context=1m,reasoning=high,fast=false] --plan
--model gemini-4-neon[context=1m,reasoning_effort=high] --resume' ] \
    || fail "shell: unexpected Cursor arguments: $cursor_args"

  # Counted from the file, not from memory: the number moves every time
  # an alias is added.
  count=$(section alias | grep -c "^g[a-z]*='\{0,1\}git " || true)
  [ "$count" = 30 ] || fail "shell: $count git aliases, expected 30"

  for name in c h g md; do
    want functions "^$name$" "function $name is missing"
  done

  # Every alias the shell defines must be one this repo wrote or one zsh ships.
  # An allowlist rather than a denylist of employer names, so it catches a leak
  # this test was never told to look for, and so no employer is named here.
  zsh -f -i -c 'alias' 2>/dev/null | cut -d= -f1 > "$zsh_home/allowed"
  sed -n 's/^[[:space:]]*alias \([^=]*\)=.*/\1/p' "$root/config/zsh/aliases.zsh" >> "$zsh_home/allowed"
  sort -u -o "$zsh_home/allowed" "$zsh_home/allowed"
  section alias | cut -d= -f1 | sort -u > "$zsh_home/loaded"
  unexpected=$(comm -23 "$zsh_home/loaded" "$zsh_home/allowed")
  [ -z "$unexpected" ] || fail "shell: aliases not in the tracked file: $(echo $unexpected)"

  # An allowed alias can still carry a work path or a work host in its body.
  deny alias '/Users/\|[a-z0-9-]\{2,\}\.\(com\|io\|dev\|net\|org\)' \
    "an alias body carries a personal path or a remote host"

  # .zprofile runs for login shells only, so a non-login probe never reads it.
  # macOS /etc/zprofile runs path_helper first and appends what .zshenv set
  # behind /usr/bin, which is the order .zprofile exists to correct.
  # PATH is scrubbed to the system minimum first. Inheriting this shell's PATH
  # would put Homebrew there already and the next assertion could never fail.
  login=$(unset ZDOTDIR; HOME=$zsh_home PATH=/usr/bin:/bin zsh -l -i -c 'print -l $path' 2>/dev/null) \
    || fail "login zsh exited non-zero"
  # Position, not presence. A Mac that once had Homebrew installed by hand
  # keeps /etc/paths.d/homebrew, so path_helper supplies /opt/homebrew/bin on
  # its own and a presence check can never fail. Only .zprofile's line puts it
  # ahead of /usr/local/bin.
  at() {
    printf '%s\n' "$login" | grep -n -x -- "$1" | head -1 | cut -d: -f1
  }
  brew_at=$(at /opt/homebrew/bin); local_at=$(at /usr/local/bin)
  repo_at=$(at "$root/bin"); usr_at=$(at /usr/bin)
  [ -n "$brew_at" ] && [ -n "$local_at" ] && [ "$brew_at" -lt "$local_at" ] \
    || fail "shell: .zprofile did not put Homebrew ahead of /usr/local/bin"
  [ -n "$repo_at" ] && [ -n "$usr_at" ] && [ "$repo_at" -lt "$usr_at" ] \
    || fail "shell: a login shell puts \$DOTFILES/bin behind /usr/bin"

  want env "^EZA_CONFIG_DIR=$zsh_home/.config/eza$" "EZA_CONFIG_DIR does not point at the tracked theme directory"
  if [ -f "$root/config/bat/themes/tokyonight_night.tmTheme" ]; then
    want env "^BAT_THEME=tokyonight_night$" "BAT_THEME does not name the tracked bat theme"
  else
    printf 'skip BAT_THEME: config/bat/themes/tokyonight_night.tmTheme is not fetched yet\n'
  fi

  ok "interactive zsh"
else
  printf 'skip interactive zsh: zsh is not on PATH\n'
fi

# `bat cache --build` is in the bootstrap task, and a theme that fails to load
# falls back silently, so the name resolving is not proof. The bootstrap task
# runs from mise without XDG_CONFIG_HOME exported, and bat defaults to
# ~/.config/bat on macOS, so both are covered here.
if command -v bat >/dev/null 2>&1; then
  bat_home=$(mktemp -d)
  mkdir -p "$bat_home/.config/bat/themes"
  # File-level, exactly as the [dotfiles] row spells it.
  ln -s "$root/config/bat/themes/tokyonight_night.tmTheme" \
        "$bat_home/.config/bat/themes/tokyonight_night.tmTheme"
  # XDG_CONFIG_HOME and XDG_CACHE_HOME are unset for these three runs. They are
  # inherited from whoever calls `mise run check`, and .zshenv exports the
  # first, so leaving them set points bat at the caller's real ~/.config/bat.
  # Unset is also the case the bootstrap task actually runs in.
  (unset XDG_CONFIG_HOME XDG_CACHE_HOME
   HOME=$bat_home bat cache --build >/dev/null 2>&1) || fail "bat cache --build"
  (unset XDG_CONFIG_HOME XDG_CACHE_HOME
   HOME=$bat_home bat --list-themes 2>/dev/null) | grep -qx 'tokyonight_night' \
    || fail "bat: the theme does not resolve through the symlink"
  # #c0caf5 is the theme's foreground. A silent fallback paints something else.
  # bat writes 24-bit colour only when COLORTERM says the terminal takes it, so
  # without this the check passes in Ghostty and fails under env -i or ssh.
  (unset XDG_CONFIG_HOME XDG_CACHE_HOME
   HOME=$bat_home BAT_THEME=tokyonight_night COLORTERM=truecolor bat --color=always --style=plain \
     "$root/config/ripgrep/config" 2>/dev/null) | grep -q '38;2;192;202;245' \
    || fail "bat: rendered colours do not come from the tracked theme"
  rm -rf "$bat_home"
  ok "bat cache --build"
else
  printf 'skip bat cache --build: bat is not on PATH\n'
fi

# Git, asked rather than grepped. That config/git/config contains the string
# `gpg.format` proves only that this commit wrote it. Whether git reads the
# file through the symlink, whether the include fires and whether the profile
# pattern matches are the three things that actually break.
if command -v git >/dev/null 2>&1; then
  # The homes the setup-git runs above wrote, so git resolves the identity
  # setup-git actually produces. git matches a profile's gitdir pattern against
  # the resolved /private/var path. mktemp hands back /var/..., so both homes
  # are physical paths, or a logical ~ would miss.
  git_home=$sg/personal-fresh/home
  git_work_home=$sg/work-fresh/home
  for h in "$git_home" "$git_work_home"; do
    mkdir -p "$h/.config" "$h/Work/repo" "$h/Personal/repo" "$h/Other/repo"
    # A directory symlink, exactly as the [dotfiles] row spells it.
    ln -s "$root/config/git" "$h/.config/git"
  done

  # GIT_CONFIG_NOSYSTEM keeps Apple's system gitconfig out of every answer.
  # XDG_CONFIG_HOME is unset for the reason the bat block unsets it: .zshenv
  # exports it into whoever runs `mise run check`, and leaving it set points
  # git at the caller's real ~/.config/git instead of this temp one.
  git_at() { # $1: the HOME to run in, then git's arguments
    # cd out of the repo first. The smoke test runs from $root, and a git that
    # starts there reads this repo's .git/config too, so one `git config --local
    # user.name` here would answer for the tracked file and pass.
    (home=$1
     shift
     unset XDG_CONFIG_HOME
     cd "$home"
     HOME=$home GIT_CONFIG_NOSYSTEM=1 git "$@")
  }
  git_probe() { git_at "$git_home" "$@"; }

  resolved=$(git_probe config --list) || fail "git: config --list failed under the temp HOME"
  for kv in \
    'gpg.format=ssh' \
    'push.default=current' \
    'push.autosetupremote=true' \
    'branch.sort=-committerdate' \
    'commit.verbose=true' \
    'diff.algorithm=histogram' \
    'diff.renames=copies' \
    'fetch.prune=true' \
    'grep.linenumber=true' \
    'grep.extendedregexp=true' \
    'help.autocorrect=prompt' \
    'init.defaultbranch=main' \
    'merge.conflictstyle=zdiff3' \
    'pull.ff=only' \
    'rebase.autostash=true' \
    'rebase.updaterefs=true' \
    'rebase.instructionformat=[%an - %ar] %s' \
    'rerere.enabled=true' \
    'rerere.autoupdate=true' \
    'credential.https://github.com.helper=!gh auth git-credential' \
    'core.pager=delta' \
    'interactive.difffilter=delta --color-only' \
    'delta.navigate=true' \
    'delta.line-numbers=true' \
    'delta.syntax-theme=tokyonight_night' \
    'delta.minus-style=syntax #4a272f' \
    'delta.minus-non-emph-style=syntax #4a272f' \
    'delta.minus-emph-style=syntax #713137' \
    'delta.minus-empty-line-marker-style=syntax #4a272f' \
    'delta.line-numbers-minus-style=#914c54' \
    'delta.plus-style=syntax #243e4a' \
    'delta.plus-non-emph-style=syntax #243e4a' \
    'delta.plus-emph-style=syntax #2c5a66' \
    'delta.plus-empty-line-marker-style=syntax #243e4a' \
    'delta.line-numbers-plus-style=#449dab' \
    'delta.line-numbers-zero-style=#3b4261' \
    'user.name=Test Person' \
    'user.email=personal@example.com' \
    'commit.gpgsign=true'
  do
    printf '%s\n' "$resolved" | grep -qxF -- "$kv" || fail "git: $kv did not resolve"
  done

  # Identity reaching git is half of it; reaching it from the untracked file is
  # the other half. --show-origin names the file that won.
  git_probe config --show-origin --get user.name | grep -q '\.gitconfig-local' \
    || fail "git: user.name does not come from ~/.gitconfig-local"
  git_probe config --get core.editor >/dev/null 2>&1 \
    && fail "git: core.editor is set; GIT_EDITOR in .zshenv is the one place the editor is named"

  # Three and no more. Anything that is a plain git invocation is a shell alias.
  aliases="gone browse churn"
  for a in $aliases; do
    git_probe config --get "alias.$a" >/dev/null || fail "git: alias $a is missing"
  done
  want=$(printf '%s\n' $aliases | wc -l | tr -d ' ')
  count=$(printf '%s\n' "$resolved" | grep -c '^alias\.' || true)
  [ "$count" = "$want" ] || fail "git: $count gitconfig aliases, expected $want"

  # Profiles, inside real repositories. Nothing else exercises the trailing
  # slash in `gitdir/i:~/Work/`, which is what makes it match subdirectories.
  # --show-origin puts a tab between the file and the value.
  tab=$(printf '\t')
  identity_is() { # $1: home, $2: repo under it, $3: email, $4: signing key name, $5: the file that wins
    git_at "$1" -C "$1/$2" init -q || fail "git: init failed in ~/$2"
    got=$(git_at "$1" -C "$1/$2" config --show-origin --get user.email || true)
    [ "$got" = "file:$1/$5$tab$3" ] \
      || fail "git: ~/$2 under $1 resolves user.email to ${got:-nothing}, not $3 from ~/$5"
    got=$(git_at "$1" -C "$1/$2" config --show-origin --get user.signingkey || true)
    [ "$got" = "file:$1/$5$tab$1/.ssh/$4.pub" ] \
      || fail "git: ~/$2 under $1 resolves user.signingkey to ${got:-nothing}, not ~/.ssh/$4.pub from ~/$5"
  }
  identity_is "$git_home" Work/repo work@example.com id_ed25519_github .gitconfig-work
  identity_is "$git_home" Personal/repo personal@example.com id_ed25519_github .gitconfig-local
  identity_is "$git_work_home" Work/repo w@example.com id_ed25519_gitlab .gitconfig-work
  identity_is "$git_work_home" Personal/repo p@example.com id_ed25519_github .gitconfig-personal
  identity_is "$git_work_home" Other/repo work@example.com id_ed25519_gitlab .gitconfig-local

  # The row is a directory symlink for one reason: it carries config/git/ignore
  # to ~/.config/git/ignore, and no other probe here would notice its absence.
  for pattern in .DS_Store ._resource .Spotlight-V100 .Trashes notes.swp \
                 CLAUDE.local.md AGENTS.local.md .claude/settings.local.json \
                 .claude/.cc-writes/log .pi/state .pi-subagents/x .pi-goal/x; do
    git_probe -C "$git_home/Personal/repo" check-ignore -q "$pattern" \
      || fail "git: the global ignore does not cover $pattern through the symlink"
  done

  # delta, the pager. Guarded on bat as well, because delta reads its syntax
  # theme out of bat's cache. The bootstrap task's `bat cache --build` is what
  # makes the name resolve, and this builds one the same way. The two
  # backgrounds below are delta's own keys and survive a syntax theme that never
  # loaded, so they cannot be the whole assertion. The theme file is tracked, so
  # its absence fails here rather than skipping.
  if command -v delta >/dev/null 2>&1 && command -v bat >/dev/null 2>&1; then
    mkdir -p "$git_home/.config/bat/themes"
    ln -s "$root/config/bat/themes/tokyonight_night.tmTheme" \
          "$git_home/.config/bat/themes/tokyonight_night.tmTheme"
    # Both XDG vars are unset for the reason the bat block unsets both: they
    # come from whoever calls `mise run check`, and a set XDG_CACHE_HOME sends
    # this build into that caller's own bat cache and reads the result back.
    (unset XDG_CONFIG_HOME XDG_CACHE_HOME
     HOME=$git_home bat cache --build >/dev/null 2>&1) \
      || fail "delta: bat cache --build failed under the temp HOME"

    # Two commits, so there is a real diff to render. setup-git's local file
    # turns gpgsign on and names a stub key, so it is off here.
    delta_repo=$git_home/Personal/repo
    printf 'one\ntwo\n' >"$delta_repo/f.txt"
    git_probe -C "$delta_repo" add f.txt || fail "delta: staging the first revision failed"
    git_probe -C "$delta_repo" -c commit.gpgsign=false commit -qm one \
      || fail "delta: the first fixture commit failed"
    printf 'one\nTWO\nthree\n' >"$delta_repo/f.txt"
    git_probe -C "$delta_repo" add f.txt || fail "delta: staging the second revision failed"
    git_probe -C "$delta_repo" -c commit.gpgsign=false commit -qm two \
      || fail "delta: the second fixture commit failed"

    # git pages to a terminal only, and this runs on a pipe, so delta is invoked
    # by hand. `core.pager = delta` reaching git is asserted in the list above.
    # The two run separately so a git failure cannot hide behind delta's exit.
    raw=$(git_probe -C "$delta_repo" log -p -1 --no-color) \
      || fail "delta: git log failed in the fixture repo"
    # Exported, not prefixed. A prefix binds to the printf, and delta is the
    # process that wants the config. COLORTERM is set for the reason the bat
    # block sets it, because delta reads it the same way.
    rendered=$(unset XDG_CONFIG_HOME XDG_CACHE_HOME
               cd "$delta_repo"
               HOME=$git_home
               GIT_CONFIG_NOSYSTEM=1
               COLORTERM=truecolor
               export HOME GIT_CONFIG_NOSYSTEM COLORTERM
               printf '%s\n' "$raw" | delta --paging=never) \
      || fail "delta: rendering the diff failed"
    # #243e4a is plus-style's background, #4a272f is minus-style's, both from the
    # tracked [delta] block.
    printf '%s' "$rendered" | grep -q '48;2;36;62;74' \
      || fail "delta: the added line carries no tokyonight plus background"
    printf '%s' "$rendered" | grep -q '48;2;74;39;47' \
      || fail "delta: the removed line carries no tokyonight minus background"
    # #c0caf5 is the tmTheme's foreground and the only byte here that proves
    # syntax-theme resolved. A name that does not exist paints both backgrounds
    # above, writes one line to stderr and exits 0.
    printf '%s' "$rendered" | grep -q '38;2;192;202;245' \
      || fail "delta: the diff text is not coloured by the tokyonight_night syntax theme"
    ok "delta pager"
  else
    printf 'skip delta pager: delta, bat or the tracked bat theme is missing\n'
  fi

  # The include is the last line of the tracked file so the machine's own file
  # wins. Nothing tracked overlaps ~/.gitconfig-local today, so the order only
  # shows itself once something does.
  printf '[init]\n\tdefaultBranch = trunk\n' >>"$git_home/.gitconfig-local"
  branch=$(git_probe config --get init.defaultBranch || true)
  [ "$branch" = trunk ] \
    || fail "git: ~/.gitconfig-local loses to the tracked config; the include is not last"

  # A warning, not a failure: a machine mid-migration is a legal state, and the
  # fresh Mac this repo targets has no ~/.gitconfig at all.
  if [ -e "$HOME/.gitconfig" ]; then
    printf 'warn ~/.gitconfig exists here, so git ignores ~/.config/git/config; move it aside\n'
  fi
  ok "git config"
else
  printf 'skip git config: git is not on PATH\n'
fi

# ssh offers github.com and gitlab.com each its own key and nothing else.
# ssh_config takes the first value per keyword, so a host stanza after Host *
# loses any keyword Host * ever sets.
host_at() {
  # The first line number of an exact Host line, or nothing.
  awk -v h="Host $1" '$0 == h { print NR; exit }' config/ssh/config
}
github_at=$(host_at github.com) gitlab_at=$(host_at gitlab.com) any_at=$(host_at '*')
[ -n "$github_at" ] && [ -n "$gitlab_at" ] && [ -n "$any_at" ] \
  || fail "ssh: config/ssh/config lacks a Host github.com, Host gitlab.com or Host * line"
[ "$github_at" -lt "$gitlab_at" ] && [ "$gitlab_at" -lt "$any_at" ] \
  || fail "ssh: the stanzas are not in the order github.com, gitlab.com, *"
# ssh -G resolves the config as a connection would and opens no key, so the
# answer is the same on a Mac without ~/.ssh/id_ed25519_gitlab. ssh takes ~
# from the passwd entry, not HOME, so a temp HOME would change nothing. -T
# stops the pseudo-terminal warning a pipe would print.
for forge in github gitlab; do
  ssh_resolved=$(ssh -T -G "$forge.com" -F config/ssh/config </dev/null) \
    || fail "ssh: ssh -G $forge.com exits non-zero"
  ids=$(printf '%s\n' "$ssh_resolved" | grep '^identityfile ' || true)
  [ "$ids" = "identityfile ~/.ssh/id_ed25519_$forge" ] \
    || fail "ssh: $forge.com is offered $(printf '%s' "${ids:-nothing}" | tr '\n' ' '), not just ~/.ssh/id_ed25519_$forge"
  printf '%s\n' "$ssh_resolved" | grep -qx 'identitiesonly yes' \
    || fail "ssh: $forge.com lacks IdentitiesOnly yes, so the agent offers every key it holds"
done
ok "ssh host stanzas"

# Tracked config files, through one probe. Each names dotted paths and the value
# it expects, so a missing path and a changed value fail separately.
#
# A numeric segment indexes a list. pi's package source sits under one, and
# without indexing that assertion would have to be dropped: a dropped
# assertion is how the yazi theme shipped with every glyph missing.
#
# The fourth argument names paths that must not resolve at all. Absence is its
# own assertion and the expected-value map cannot make it, because a missing
# path is how that map reports a failure.
probe_yaml() {
  # A label, the file, a JSON object of path to expected value, and optionally a
  # JSON array of paths that must be absent.
  [ -f "$2" ] || fail "$1: $2 is missing"
  cfg_json=$(yq -p yaml -o json "$2") || fail "$2 does not parse"
  SRC=$2 CFG_JSON=$cfg_json WANT_JSON=$3 ABSENT_JSON=${4:-[]} python3 - <<'PROBE' || fail "$1"
import sys, os, json

cfg = json.loads(os.environ["CFG_JSON"])
src = os.environ["SRC"]
errs = []
missing = object()

def resolve(path):
    node = cfg
    for key in path.split("."):
        if isinstance(node, list):
            if not key.isdigit() or int(key) >= len(node):
                return missing
            node = node[int(key)]
            continue
        if not isinstance(node, dict) or key not in node:
            return missing
        node = node[key]
    return node

for path, expected in json.loads(os.environ["WANT_JSON"]).items():
    got = resolve(path)
    if got is missing:
        errs.append(f"{src}: {path} is missing")
    elif got != expected:
        errs.append(f"{src}: {path} is {got!r}, expected {expected!r}")

for path in json.loads(os.environ["ABSENT_JSON"]):
    got = resolve(path)
    # An empty array is a present key, and the write this catches makes one.
    if got is not missing:
        errs.append(f"{src}: {path} is present as {got!r}, expected absent")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PROBE
  ok "$1"
}


# The eza theme, out of the zsh block where it used to live. Nothing here needs
# zsh, so a machine without one skipped it for no reason.
#
# It used to assert only that the file parses, weaker than every other theme
# probe here. colourful is what eza wants before it honours most of the file,
# the directory colour is the one most visible on screen, and the last key in
# the file catches a truncated fetch. A fetch through a markdown converter has
# already stripped one tracked theme in this repo.
probe_yaml "eza theme" config/eza/theme.yml '{
  "colourful": true,
  "filekinds.directory.foreground": "#7aa2f7",
  "broken_path_overlay.foreground": "#ff007c"
}'

# lazygit, parsed rather than run. It has no flag that dumps the config it
# resolved, only its defaults, and it wants a terminal. One theme colour is
# enough: it fails when the theme block is absent, truncated or recoloured.
# git.paging is lazygit's old pager key, which 0.66 migrates away from by
# rewriting this file through the symlink.
probe_yaml "lazygit config" config/lazygit/config.yml '{
  "os.editPreset": "nvim-remote",
  "gui.nerdFontsVersion": "3",
  "disableStartupPopups": true,
  "git.diffRenderers.0.colorArg": "always",
  "git.diffRenderers.0.command": "delta --dark --paging=never",
  "gui.theme.activeBorderColor": ["#ff9e64", "bold"]
}' '["git.paging"]'

# The shared instruction file, which both agents read through their own
# symlink. `mise run refresh-unslop` rewrites everything between the markers,
# so the three ways it can go wrong are a marker that is not there exactly
# once, a block carrying no rules, and a fetch that took the user's own rules
# down with it. The last one is why this probe reads above the first marker.
#
# Counting the rules rather than asking whether the block is empty is the same
# lesson the yazi theme taught: a fetch through a markdown converter stripped
# every glyph from that file and it still parsed. Upstream calls its rule
# numbers stable ids and leaves a gap when it drops one, so the count only ever
# grows and a floor cannot go red on an honest upstream change.
#
# A missing file never reaches here: the manifest section above fails on any
# [dotfiles] row whose source does not exist.
AGENTS_FILE=home/.agents/AGENTS.md python3 - <<'AGENTS' || fail "shared instruction file"
import sys, os, re, pathlib

src = os.environ["AGENTS_FILE"]
text = pathlib.Path(src).read_text()
start, end = "<!-- unslop:start -->", "<!-- unslop:end -->"
errs = []

for marker in (start, end):
    seen = text.count(marker)
    if seen != 1:
        errs.append(f"{src}: {marker} appears {seen} times, expected once")

if not errs:
    above, _, rest = text.partition(start)
    block = rest.partition(end)[0]
    # The attribution comment refresh-unslop writes itself is not content. A
    # fetch that left only that behind has lost the rules.
    body = re.sub(r"<!--.*?-->", "", block, flags=re.S)
    rules = len(re.findall(r"^\d+\. ", body, flags=re.M))
    if not above.strip():
        errs.append(f"{src}: nothing above {start}; the user's own rules are gone")
    if rules < 10:
        errs.append(f"{src}: the block between the markers carries {rules} "
                    "numbered rules, expected at least 10")

# Claude Code and Cursor CLI both read the file. In these two sections their
# worktree and .scratch steps differ, so each Claude Code mechanism sits in a
# list item of its own that names the agent, and each section has a Cursor CLI
# item. A new Claude tool name needs adding to the pattern.
claude_only = re.compile(r"EnterWorktree|ExitWorktree|worktree guard|\bBash\b|\bwith Read\b")
for heading in ("Worktrees", "Scratch notes"):
    m = re.search(rf"^## {heading}\n(.*?)(?=^## |\Z)", text, flags=re.M | re.S)
    if not m:
        errs.append(f"{src}: no '## {heading}' section")
        continue
    items = []
    for line in m.group(1).splitlines():
        if re.match(r"\s*- ", line):
            items.append(line.strip()[2:])
        elif line.strip() and items:
            items[-1] += " " + line.strip()
    for item in items:
        if claude_only.search(item) and not item.startswith("In Claude Code,"):
            errs.append(f"{src}: '{heading}' names a Claude Code mechanism in an item "
                        f"that doesn't start 'In Claude Code,': {item[:60]}")
    if not any(i.startswith("In Cursor CLI,") for i in items):
        errs.append(f"{src}: '{heading}' has no item starting 'In Cursor CLI,'")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
AGENTS
ok "shared instruction file"

# Claude Code's settings are no longer tracked: each Mac keeps its own, and
# setup-claude merges the shared deny list and settings in. The fragment's
# list is asserted whole rather than counted, since a count of thirteen passes
# a file where `~/.ssh/**` became `~/.ssh.bak/**`. Nothing but allow and deny
# may sit under permissions, because the task merges only the lists there and
# would drop the rest silently. The empty allow is what lets Cursor CLI read
# the file's permissions, because its schema wants both lists.
probe_yaml "claude shared settings" home/.claude/settings.shared.json '{
  "statusLine.type": "command",
  "statusLine.command": "~/.claude/statusline.sh",
  "syncClaudeAiSkills": false,
  "autoMemoryEnabled": false,
  "permissions.allow": [],
  "permissions.deny": [
    "Read(.env)",
    "Read(.env.*)",
    "Read(secrets/**)",
    "Read(~/.ssh/**)",
    "Edit(~/.ssh/**)",
    "Read(~/.aws/**)",
    "Edit(~/.aws/**)",
    "Read(~/.config/gh/hosts.yml)",
    "Edit(~/.config/gh/hosts.yml)",
    "Read(~/.claude.json)",
    "Edit(~/.claude.json)",
    "Read(~/.pi/agent/auth.json)",
    "Edit(~/.pi/agent/auth.json)"
  ]
}'
[ "$(jq -c '.permissions | keys' home/.claude/settings.shared.json)" = '["allow","deny"]' ] \
  || fail "home/.claude/settings.shared.json holds other than allow and deny under permissions, which is all setup-claude merges there"

# The work Mac's lists, asserted whole for the reason the shared list is.
# setup-claude:work merges only these two lists, so anything else in the file
# would be dropped silently.
probe_yaml "claude work settings" home/.claude/settings.work.json '{
  "permissions.deny": [
    "Bash(kubectl *secret*)",
    "Bash(kubectl *--raw*)",
    "Read(~/.kube/config)",
    "Edit(~/.kube/config)",
    "Bash(vault *kv get*)",
    "Bash(vault *read *)",
    "Bash(vault *print*)",
    "Bash(vault *token*)",
    "Bash(vault *login*)",
    "Bash(vault *unwrap*)",
    "Bash(*VAULT_TOKEN*)",
    "Read(.vault-token)",
    "Read(~/.vault-token)",
    "Edit(~/.vault-token)",
    "Read(~/.vault)",
    "Bash(aws *get-login-password*)",
    "Bash(aws *get-authorization-token*)",
    "Bash(aws *export-credentials*)",
    "Bash(aws *get-session-token*)",
    "Bash(aws *get-secret-value*)",
    "Bash(aws *--with-decryption*)",
    "Bash(aws *assume-role*)",
    "Bash(aws *get-role-credentials*)",
    "Bash(docker-credential-*)",
    "Read(~/.docker/config.json)",
    "Edit(~/.docker/config.json)",
    "Read(~/.ecr/**)",
    "Read(~/.config/helm/registry/**)",
    "Bash(helm get *)",
    "Bash(helm * get *)",
    "Bash(helm *status *-o*)",
    "Bash(helm *--dry-run=server*)",
    "Bash(helm *--dry-run server*)",
    "Bash(helm *--validate*)",
    "Bash(helm *registry login*)",
    "Read(~/.config/helm/repositories.yaml)",
    "Read(~/.config/gcloud/**)",
    "Edit(~/.config/gcloud/**)",
    "Bash(gcloud *print-access-token*)",
    "Bash(gcloud *print-identity-token*)",
    "Bash(gcloud *config-helper*)",
    "Bash(gcloud *secrets*)",
    "Bash(*kubeauth*)",
    "Read(~/.testkube/**)",
    "Edit(~/.testkube/**)",
    "Bash(glab auth *token*)",
    "Bash(glab auth status *-t*)",
    "Bash(glab config *token*)",
    "Read(~/.config/glab-cli/config.yml)",
    "Edit(~/.config/glab-cli/config.yml)",
    "Read(~/.*/cache/auth/**)",
    "Read(~/.*/cache/aws-auth/**)",
    "Read(~/.*/cache/aks-auth/**)",
    "Read(~/.m2/settings.xml*)",
    "Read(~/.npmrc*)",
    "Read(~/.netrc*)",
    "Read(~/.config/pip/pip.conf*)",
    "Read(~/.config/uv/uv.toml*)",
    "Read(~/.nuget/NuGet/NuGet.Config*)",

    "ReportFindings",
    "mcp__claude_ai_Notion__notion-calendar-*",
    "mcp__claude_ai_Notion__notion-create-meeting-note",
    "mcp__claude_ai_Notion__notion-link-meeting-note-to-calendar-event",
    "mcp__claude_ai_Notion__notion-query-meeting-notes",
    "mcp__claude_ai_Notion__notion-convert-to-meetings-database",
    "mcp__claude_ai_Notion__notion-search-agents",
    "mcp__claude_ai_Notion__notion-spawn-session",
    "mcp__claude_ai_Notion__notion-send-message-to-session",
    "mcp__claude_ai_Notion__notion-get-session-status",
    "mcp__claude_ai_Notion__notion-wait-session",
    "mcp__claude_ai_Notion__notion-stop-session",
    "mcp__claude_ai_Notion__notion-query-sessions",
    "mcp__claude_ai_Notion__notion-search-sessions",
    "mcp__claude_ai_Notion__notion-list-session-events",
    "mcp__claude_ai_Notion__notion-read-session-event",
    "mcp__claude_ai_Notion__notion-get-enabled-skills",
    "mcp__claude_ai_Notion__notion-download-skill",
    "mcp__claude_ai_Notion__notion-upload-skill",
    "mcp__claude_ai_Notion__notion-convert-page-to-skill",
    "mcp__claude_ai_Notion__notion-update-skill-settings",
    "mcp__claude_ai_Notion__notion-get-tool-access",
    "mcp__claude_ai_Notion__notion-get-sidebar-tabs",
    "mcp__claude_ai_Notion__notion-update-sidebar-tabs",
    "mcp__claude_ai_Notion__notion-update-page-favorites",
    "mcp__claude_ai_Notion__notion-list-pages",
    "mcp__claude_ai_Notion__notion-get-setup-guide",
    "mcp__claude_ai_Notion__notion-complete-mcp-setup",
    "mcp__claude_ai_Grafana_Cloud__query_azure_log_analytics",
    "mcp__claude_ai_Grafana_Cloud__query_azure_monitor_metrics",
    "mcp__claude_ai_Grafana_Cloud__query_azure_resource_graph",
    "mcp__claude_ai_Grafana_Cloud__get_xray_trace",
    "mcp__claude_ai_Grafana_Cloud__search_xray_traces",
    "mcp__claude_ai_Grafana_Cloud__query_quickwit",
    "mcp__claude_ai_Grafana_Cloud__get_notebook_by_uid",
    "mcp__claude_ai_Grafana_Cloud__list_notebooks",
    "mcp__claude_ai_Grafana_Cloud__search_notebooks",
    "mcp__claude_ai_Grafana_Cloud__render_notebook_pdf",
    "mcp__claude_ai_Grafana_Cloud__get_snapshot",
    "mcp__claude_ai_Grafana_Cloud__list_snapshots",
    "mcp__claude_ai_Grafana_Cloud__send_feedback",
    "mcp__claude_ai_Grafana_Cloud__search_plugin_information",
    "mcp__claude_ai_Grafana_Cloud__user_info",
    "mcp__claude_ai_Grafana_Cloud__list_investigations",
    "mcp__claude_ai_Grafana_Cloud__get_investigation",
    "mcp__claude_ai_Grafana_Cloud__get_investigation_report",
    "mcp__claude_ai_Grafana_Cloud__list_investigation_evidence",
    "mcp__claude_ai_Grafana_Cloud__get_investigation_thread",
    "mcp__claude_ai_Grafana_Cloud__list_investigation_profiles",
    "mcp__claude_ai_Grafana_Cloud__wait_for_investigation",
    "mcp__claude_ai_Grafana_Cloud__get_assistant_conversation",
    "mcp__claude_ai_Grafana_Cloud__agento11y_manage_agents",
    "mcp__claude_ai_Grafana_Cloud__agento11y_manage_conversations",
    "mcp__claude_ai_Grafana_Cloud__agento11y_manage_generations",
    "mcp__claude_ai_Grafana_Cloud__list_sql_databases",
    "mcp__claude_ai_Grafana_Cloud__list_sql_tables",
    "mcp__claude_ai_Grafana_Cloud__describe_sql_table",
    "mcp__claude_ai_Grafana_Cloud__list_graphite_metrics",
    "mcp__claude_ai_Grafana_Cloud__list_graphite_tags",
    "mcp__claude_ai_Grafana_Cloud__query_graphite",
    "mcp__claude_ai_Grafana_Cloud__query_graphite_density",
    "mcp__claude_ai_Grafana_Cloud__get_resource_description",
    "mcp__claude_ai_Grafana_Cloud__get_resource_permissions",
    "mcp__claude_ai_Grafana_Cloud__get_role_assignments",
    "mcp__claude_ai_Grafana_Cloud__get_role_details",
    "mcp__claude_ai_Grafana_Cloud__list_all_roles",
    "mcp__claude_ai_Grafana_Cloud__list_team_roles",
    "mcp__claude_ai_Grafana_Cloud__list_teams",
    "mcp__claude_ai_Grafana_Cloud__list_user_roles",
    "mcp__claude_ai_Grafana_Cloud__list_users_by_org",
    "mcp__claude_ai_Linear__ListReviewCriteria",
    "mcp__claude_ai_Linear__SaveReviewCriterion",
    "mcp__claude_ai_Linear__DeleteReviewCriterion",
    "mcp__claude_ai_Linear__ListCustomers",
    "mcp__claude_ai_Linear__DeleteCustomer",
    "mcp__claude_ai_Linear__ShareDocument",
    "mcp__claude_ai_Linear__ListReleases",
    "mcp__claude_ai_Linear__ListReleasePipelines",
    "mcp__claude_ai_Linear__ListReleaseNotes",
    "mcp__claude_ai_Linear__ListUserSkills",
    "mcp__claude_ai_Linear__CreateUserSkill",
    "mcp__claude_ai_Linear__UpdateUserSkill",
    "mcp__claude_ai_Linear__DeleteUserSkill",
    "mcp__claude_ai_Linear__ListEligibleTeamsForSkillSharing",
    "mcp__claude_ai_Linear__ListWorkspaceResources",
    "mcp__claude_ai_Linear__CreateWorkspaceResource",
    "mcp__claude_ai_Linear__UpdateWorkspaceResource",
    "mcp__claude_ai_Linear__DeleteWorkspaceResource",
    "mcp__claude_ai_Linear__ListTeamResources",
    "mcp__claude_ai_Linear__CreateTeamResource",
    "mcp__claude_ai_Linear__UpdateTeamResource",
    "mcp__claude_ai_Linear__DeleteTeamResource",
    "mcp__claude_ai_Linear__PinDocument",
    "mcp__claude_ai_Linear__ListCustomerRequests",
    "mcp__claude_ai_Linear__CreateCustomer",
    "mcp__claude_ai_Linear__UpdateCustomer",
    "mcp__claude_ai_Linear__CreateCustomerRequest",
    "mcp__claude_ai_Linear__UpdateCustomerRequest",
    "mcp__claude_ai_Linear__DeleteCustomerRequest",
    "mcp__claude_ai_Linear__AggregateCustomerRequests",
    "mcp__claude_ai_Linear__SuggestCustomerProperties",
    "mcp__claude_ai_Linear__SuggestCustomerRequestProperties",
    "mcp__claude_ai_Linear__CreateAttachmentFromUpload",
    "mcp__claude_ai_Linear__DeleteAttachment",
    "mcp__claude_ai_Linear__RerunPullRequestReview",
    "mcp__claude_ai_Linear__UpdatePullRequestReviewFinding",
    "mcp__claude_ai_Linear__GetRiskAssessment",
    "mcp__claude_ai_Linear__UpdateRiskAssessment",
    "mcp__claude_ai_Linear__CreateRelease",
    "mcp__claude_ai_Linear__UpdateRelease",
    "mcp__claude_ai_Linear__CreateReleaseNote",
    "mcp__claude_ai_Linear__UpdateReleaseNote",
    "mcp__claude_ai_Linear__GenerateReleaseNoteContent",
    "mcp__claude_ai_Linear__SuggestReleaseProperties",
    "mcp__claude_ai_Linear__CreateAutomation",
    "mcp__claude_ai_Linear__EditAutomation",
    "mcp__claude_ai_Linear__UpdateAutomation",
    "mcp__claude_ai_Linear__DeleteAutomation",
    "mcp__claude_ai_Linear__ListAutomations",
    "mcp__claude_ai_Linear__RunAutomation",
    "mcp__claude_ai_Linear__ListAutomationRepositories",
    "mcp__claude_ai_Linear__AddTeamMember",
    "mcp__claude_ai_Linear__BulkAddTeamMember",
    "mcp__claude_ai_Linear__RemoveTeamMember",
    "mcp__claude_ai_Linear__UpdateTeamMemberRole",
    "mcp__claude_ai_Linear__CreateTeam",
    "mcp__claude_ai_Linear__UpdateTeam",
    "mcp__claude_ai_Linear__CreateProjectSlackChannel",
    "mcp__claude_ai_Slack__slack_read_list",
    "mcp__claude_ai_Slack__slack_read_list_comments",
    "mcp__claude_ai_Slack__slack_create_list",
    "mcp__claude_ai_Slack__slack_update_list",
    "mcp__claude_ai_Slack__slack_add_list_record",
    "mcp__claude_ai_Slack__slack_update_list_record",
    "mcp__claude_ai_Slack__slack_add_list_comment",
    "mcp__claude_ai_Slack__slack_update_list_comment",
    "mcp__claude_ai_Slack__slack_get_file_upload_url",
    "mcp__claude_ai_Slack__slack_complete_file_upload",
    "mcp__claude_ai_Slack__slack_create_conversation",
    "mcp__claude_ai_Slack__slack_add_reaction",
    "mcp__claude_ai_Slack__slack_search_emojis",
    "mcp__claude_ai_Notion__notion-get-context"
  ],
  "permissions.ask": [
    "Bash(kubectl *apply *)",
    "Bash(kubectl *create *)",
    "Bash(kubectl *delete *)",
    "Bash(kubectl *edit *)",
    "Bash(kubectl *patch *)",
    "Bash(kubectl *replace *)",
    "Bash(kubectl *scale *)",
    "Bash(kubectl *rollout restart *)",
    "Bash(kubectl *rollout undo *)",
    "Bash(kubectl *rollout pause *)",
    "Bash(kubectl *rollout resume *)",
    "Bash(kubectl *exec *)",
    "Bash(kubectl *port-forward *)",
    "Bash(kubectl *drain *)",
    "Bash(kubectl *cp *)",
    "Bash(kubectl *debug *)",
    "Bash(vault *)",
    "Bash(aws * create-*)",
    "Bash(aws * delete-*)",
    "Bash(aws * put-*)",
    "Bash(aws * update-*)",
    "Bash(aws * modify-*)",
    "Bash(aws * terminate-*)",
    "Bash(aws * invoke*)",
    "Bash(aws * send-command*)",
    "Bash(aws * execute-command*)",
    "Bash(aws * start-session*)",
    "Bash(aws *s3 rm *)",
    "Bash(aws *s3 mv *)",
    "Bash(aws *s3 sync *)",
    "Bash(docker *push *)",
    "Bash(docker *push)",
    "Bash(helm *install *)",
    "Bash(helm *upgrade *)",
    "Bash(helm *uninstall *)",
    "Bash(helm *delete *)",
    "Bash(helm del *)",
    "Bash(helm * del *)",
    "Bash(helm un *)",
    "Bash(helm * un *)",
    "Bash(helm *rollback *)",
    "Bash(helm *test *)",
    "Bash(helm *push *)",
    "Bash(helm *plugin add*)",
    "Bash(helm *plugin update*)",
    "Bash(helm *plugin up *)",
    "Bash(helm *repo add *)",
    "Bash(gcloud *)",
    "Bash(*testkube *run *)",
    "Bash(*testkube *run)",
    "Bash(*testkube *create *)",
    "Bash(*testkube *create)",
    "Bash(*testkube *update *)",
    "Bash(*testkube *update)",
    "Bash(*testkube *delete *)",
    "Bash(*testkube *delete)",
    "Bash(*testkube *abort *)",
    "Bash(*testkube *abort)",
    "Bash(*testkube *cancel *)",
    "Bash(*testkube *cancel)",
    "Bash(*testkube *set *)",
    "Bash(*testkube *set)",
    "Bash(*testkube *enable *)",
    "Bash(*testkube *enable)",
    "Bash(*testkube *disable *)",
    "Bash(*testkube *disable)",
    "Bash(*testkube *purge *)",
    "Bash(*testkube *purge)",
    "Bash(*testkube *migrate *)",
    "Bash(*testkube *migrate)",
    "Bash(*testkube *agent *)",
    "Bash(*testkube *agent)",
    "Bash(*testkube *cloud *)",
    "Bash(*testkube *cloud)",
    "Bash(*testkube *pro *)",
    "Bash(*testkube *pro)",
    "Bash(*testkube *login *)",
    "Bash(*testkube *login)",
    "Bash(*testkube *init *)",
    "Bash(*testkube *init)",
    "Bash(*testkube *install *)",
    "Bash(*testkube *install)",
    "Bash(*testkube *upgrade *)",
    "Bash(*testkube *upgrade)",
    "Bash(*testkube *devbox *)",
    "Bash(*testkube *devbox)",
    "Bash(*testkube *create-ticket *)",
    "Bash(*testkube *create-ticket)",
    "Bash(*testkube *debug *)",
    "Bash(*testkube *debug)",
    "Bash(*testkube *mcp *)",
    "Bash(*testkube *mcp)",
    "Bash(git *push *--force*)",
    "Bash(git *push -f*)",
    "Bash(git *push * -f*)",
    "Bash(git *push * +*)",
    "Bash(git *push *--delete*)",
    "Bash(git *push -d*)",
    "Bash(git *push * -d*)",
    "Bash(git *push * :**)",
    "Bash(git *push *--mirror*)",
    "Bash(git *push *--prune*)",
    "Bash(glab mr merge *)"
  ]
}'
[ "$(yq -p json -o json -I0 'del(.permissions.deny, .permissions.ask) | [.. | select(tag != "!!map")] | length' home/.claude/settings.work.json)" = 0 ] \
  || fail "home/.claude/settings.work.json holds more than permissions.deny and permissions.ask, which setup-claude:work never merges"
# An entry in both fragments says one file is out of date, and the work Mac
# would carry it once anyway.
cc_both=$(yq -p json -o json -I0 '.permissions.deny' home/.claude/settings.shared.json \
  | jq -c --slurpfile work home/.claude/settings.work.json \
      '[.[] | select(IN($work[0].permissions | (.deny // [])[], (.ask // [])[]))]') \
  || fail "claude work settings: the overlap check could not read both fragments"
[ "$cc_both" = "[]" ] || fail "claude work settings: in both fragments: $cc_both"
# Claude Code reads a rule ending in :* as a literal prefix, so any other * in
# it stops being a wildcard and the rule never matches. A :* anywhere else
# draws a warning but matches as a literal : and a wildcard, so the :branch
# push ask keeps its :** despite the warning.
cc_prefix=$(jq -c -s '[.[].permissions | (.deny // [])[], (.ask // [])[] | select(endswith(":*)"))]' \
    home/.claude/settings.shared.json home/.claude/settings.work.json) \
  || fail "claude work settings: the prefix-syntax check could not read both fragments"
[ "$cc_prefix" = "[]" ] || fail "claude work settings: rules ending in :* match as a literal prefix: $cc_prefix"

# setup-claude, run the way mise runs it, in a temp HOME against a claude stub
# that logs. CLAUDE_HAS names what the stub reports as present already.
cc=$tmp_home/setup-claude
mkdir -p "$cc/stubs"
cat >"$cc/stubs/claude" <<'EOF'
#!/bin/sh
case "$*" in
  "plugin marketplace list --json")
    case "$CLAUDE_HAS" in *market*) echo '[{"name": "claude-plugins-official"}]' ;; *) echo '[]' ;; esac ;;
  "plugin list --json")
    case "$CLAUDE_HAS" in *plugin*) echo '[{"id": "mattpocock-skills@claude-plugins-official"}]' ;; *) echo '[]' ;; esac ;;
  *) echo "claude $*" >>"$CC_LOG" ;;
esac
EOF
chmod +x "$cc/stubs/claude"
cc_run=$(yq -p toml -o json mise.toml | yq -r '.tasks."setup-claude".run' | sed "s|{{ config_root }}|$root|g") \
  || fail "setup-claude has no run text"
# The merge gets jq's own directory on PATH, never mise's shims. Under the
# temp HOME a shim cannot read the caller's mise trust, so it refuses this
# repo's mise.work.toml and jq never runs.
cc_shims=${MISE_DATA_DIR:-$HOME/.local/share/mise}/shims
cc_jq=$(PATH=$(printf '%s\n' "$PATH" | tr : '\n' | grep -Fvx "$cc_shims" | paste -sd : -); command -v jq) \
  || fail "setup-claude: no jq on PATH outside $cc_shims"
cc_jq_dir=$(dirname "$cc_jq")
setup_claude() { # $1: what the stub already has
  : >"$cc/log"
  HOME=$cc/home PATH=$cc/stubs:$cc_jq_dir:/usr/bin:/bin CC_LOG=$cc/log CLAUDE_HAS=$1 \
    /bin/sh -c "$cc_run" 2>"$cc/err" || fail "setup-claude exited nonzero: $(cat "$cc/err")"
}
cc_deny=$(yq -p json -o json -I0 '.permissions.deny' home/.claude/settings.shared.json)
cc_rest=$(jq -c 'del(.permissions)' home/.claude/settings.shared.json)

# A fresh Mac gets the shared list and settings and nothing else. The
# comparison is of the whole file, so a merge that wrote an empty ask array
# fails here.
rm -rf "$cc/home"
setup_claude ""
[ "$(jq -c . "$cc/home/.claude/settings.json")" = "$(jq -c -n --argjson deny "$cc_deny" --argjson rest "$cc_rest" '{permissions: {allow: [], deny: $deny}} + $rest')" ] \
  || fail "setup-claude on a fresh Mac wrote: $(cat "$cc/home/.claude/settings.json")"
[ "$(cat "$cc/log")" = "claude plugin marketplace add anthropics/claude-plugins-official
claude plugin install mattpocock-skills@claude-plugins-official --scope user" ] \
  || fail "setup-claude on a fresh Mac ran: $(cat "$cc/log")"

# A Mac's own keys, its own deny entry and its order survive, and a shared
# entry it already has is not added twice. Every shared key replaces the
# Mac's whole, such as the status line with its padding, because the repo
# owns those settings.
printf '%s\n' '{"theme": "light", "model": "sonnet", "syncClaudeAiSkills": true, "autoMemoryEnabled": true, "statusLine": {"type": "command", "command": "mine", "padding": 2}, "permissions": {"defaultMode": "auto", "deny": ["Read(mine)", "Read(.env)"]}}' \
  >"$cc/home/.claude/settings.json"
setup_claude "market plugin"
cc_got=$(yq -p json -o json -I0 '[.theme, .permissions.defaultMode, .permissions.deny[0], .permissions.deny[1], (.permissions.deny | length)]' "$cc/home/.claude/settings.json")
[ "$cc_got" = "[\"light\",\"auto\",\"Read(mine)\",\"Read(.env)\",14]" ] \
  || fail "setup-claude lost or reordered a Mac's own settings: $cc_got"
cc_kept=$(jq -c --argjson rest "$cc_rest" '. as $s | [$rest | to_entries[] | select(.value != $s[.key]) | .key]' "$cc/home/.claude/settings.json")
[ "$cc_kept" = "[]" ] || fail "setup-claude left a Mac's own value for: $cc_kept"
[ -s "$cc/log" ] && fail "setup-claude reinstalled what was present: $(cat "$cc/log")"

# A second run changes nothing, so the file is not rewritten under Claude Code.
cc_before=$(stat -f "%i %m" "$cc/home/.claude/settings.json")
sleep 1
setup_claude "market plugin"
[ "$(stat -f "%i %m" "$cc/home/.claude/settings.json")" = "$cc_before" ] || fail "setup-claude rewrote an unchanged file"
ok "setup-claude"

# setup-claude:work, run the way setup-claude is above but with no claude on
# PATH, so the deny check fails at once and makes no model call. The task must
# still pass and only warn. jq gets a directory of its own, because brew's
# bin directory holds a real claude.
ccw_run=$(yq -p toml -o json mise.work.toml | yq -r '.tasks."setup-claude:work".run // ""' | sed "s|{{ config_root }}|$root|g") \
  || fail "setup-claude:work's run text could not be read from mise.work.toml"
[ -n "$ccw_run" ] || fail "setup-claude:work has no run text in mise.work.toml"
mkdir -p "$cc/jq-only"
ln -sf "$cc_jq" "$cc/jq-only/jq"
setup_claude_work() {
  HOME=$cc/home PATH=$cc/jq-only:/usr/bin:/bin \
    /bin/sh -c "$ccw_run" 2>"$cc/err" || fail "setup-claude:work exited nonzero: $(cat "$cc/err")"
}
ccw_deny=$(yq -p json -o json -I0 '.permissions.deny' home/.claude/settings.work.json)
ccw_ask=$(yq -p json -o json -I0 '.permissions.ask' home/.claude/settings.work.json)

rm -rf "$cc/home"
setup_claude_work
[ "$(yq -p json -o json -I0 '.' "$cc/home/.claude/settings.json")" = "{\"permissions\":{\"deny\":$ccw_deny,\"ask\":$ccw_ask}}" ] \
  || fail "setup-claude:work on a fresh Mac wrote: $(cat "$cc/home/.claude/settings.json")"
grep -q 'claude is not on PATH' "$cc/err" && grep -q 'warning: check-claude-denies failed' "$cc/err" \
  || fail "setup-claude:work did not warn that the deny check could not run: $(cat "$cc/err")"

# After setup-claude, as bootstrap runs them: the work entries follow the shared ones.
rm -rf "$cc/home"
setup_claude "market plugin"
setup_claude_work
ccw_want=$(printf '%s\n%s\n' "$cc_deny" "$ccw_deny" | jq -c -s --argjson rest "$cc_rest" '{permissions: {allow: [], deny: add, ask: '"$ccw_ask"'}} + $rest')
[ "$(yq -p json -o json -I0 '.' "$cc/home/.claude/settings.json")" = "$ccw_want" ] \
  || fail "setup-claude:work after setup-claude wrote: $(cat "$cc/home/.claude/settings.json")"

# A Mac's own keys and entries keep their place, and a work entry it already
# has is neither moved nor added twice.
printf '%s\n' '{"model": "opus", "permissions": {"defaultMode": "auto", "deny": ["Read(mine)", "Bash(glab auth *token*)"], "ask": ["Bash(mine *)"]}}' \
  >"$cc/home/.claude/settings.json"
chmod 600 "$cc/home/.claude/settings.json"
ccw_inode=$(stat -f %i "$cc/home/.claude/settings.json")
setup_claude_work
ccw_got=$(yq -p json -o json -I0 '[.model, .permissions.defaultMode, .permissions.deny[0:2], .permissions.ask[0]]' "$cc/home/.claude/settings.json")
[ "$ccw_got" = '["opus","auto",["Read(mine)","Bash(glab auth *token*)"],"Bash(mine *)"]' ] \
  || fail "setup-claude:work lost or reordered a Mac's own settings: $ccw_got"
ccw_lists=$(jq -c --argjson deny "$ccw_deny" --argjson ask "$ccw_ask" '[
    (.permissions.deny | length == (unique | length)), (.permissions.ask | length == (unique | length)),
    ($deny - .permissions.deny == []), ($ask - .permissions.ask == []),
    (.permissions.deny | length), (.permissions.ask | length)
  ]' "$cc/home/.claude/settings.json")
# The Mac's one own entry plus 201 work denies, and its one own entry plus
# 103 work asks.
[ "$ccw_lists" = "[true,true,true,true,202,104]" ] \
  || fail "setup-claude:work left duplicates or missing entries (unique deny, unique ask, all deny, all ask, counts): $ccw_lists"
# A run that changes the file keeps its mode and inode. mktemp makes 600
# files, so the mode alone would pass a merge that moved its temp file over.
[ "$(stat -f %Lp "$cc/home/.claude/settings.json")" = 600 ] \
  || fail "setup-claude:work changed the file's mode to $(stat -f %Lp "$cc/home/.claude/settings.json")"
[ "$(stat -f %i "$cc/home/.claude/settings.json")" = "$ccw_inode" ] \
  || fail "setup-claude:work replaced the file instead of writing it in place"

ccw_before=$(stat -f "%i %m" "$cc/home/.claude/settings.json")
sleep 1
setup_claude_work
[ "$(stat -f "%i %m" "$cc/home/.claude/settings.json")" = "$ccw_before" ] || fail "setup-claude:work rewrote an unchanged file"
ok "setup-claude:work"

# The merge's fragment check passes on jq's own error, so a jq that cannot run
# is not reported as a broken fragment.
mcs_run() { # $1: the directory whose jq the merge uses, $2: the fragment
  HOME=$cc/home PATH=$1:/usr/bin:/bin "$root/bin/merge-claude-settings" "$2" >/dev/null 2>"$cc/err"
}
mkdir -p "$cc/badjq"
printf '#!/bin/sh\necho "jq stub cannot run" >&2\nexit 2\n' >"$cc/badjq/jq"
chmod +x "$cc/badjq/jq"
printf '{' >"$cc/broken.json"
printf '[]' >"$cc/array.json"
mcs_run "$cc_jq_dir" "$cc/broken.json" && fail "merge-claude-settings merged a fragment that is not JSON"
case $(cat "$cc/err") in
  *"$cc/broken.json does not parse as a JSON object: jq: parse error"*) ;;
  *) fail "merge-claude-settings on a fragment that is not JSON said: $(cat "$cc/err")" ;;
esac
mcs_run "$cc_jq_dir" "$cc/array.json" && fail "merge-claude-settings merged a fragment that is an array"
[ "$(cat "$cc/err")" = "merge-claude-settings: $cc/array.json does not parse as a JSON object" ] \
  || fail "merge-claude-settings on an array fragment said: $(cat "$cc/err")"
mcs_run "$cc/badjq" "$root/home/.claude/settings.work.json" && fail "merge-claude-settings ran with a jq that cannot run"
case $(cat "$cc/err") in
  *"jq stub cannot run"*) ;;
  *) fail "merge-claude-settings hid jq's own error: $(cat "$cc/err")" ;;
esac
ok "merge-claude-settings errors"

# The work fragment for Cursor CLI. static keeps its own updater off. Its one
# permission lets an edit in a worktree run without a prompt, for a session
# started in the main checkout. It carries no denies, because
# merge-cursor-config generates them.
cur_frag=$root/home/.config/cursor/cli-config.work.json
cur_got=$(jq -c '[type, .channel, .approvalMode, .permissions]' "$cur_frag" 2>&1) \
  || fail "cursor fragment: $cur_frag does not parse: $cur_got"
[ "$cur_got" = '["object","static","auto-review",{"allow":["Write(~/projects/**/*.worktrees/**)"]}]' ] \
  || fail "cursor fragment: [type, channel, approvalMode, permissions] is $cur_got"
ok "cursor fragment"

# Cursor CLI's MCP servers. Each entry holds a url and nothing else, so no
# entry starts a local command or carries a header.
cur_mcp=$root/home/.cursor/mcp.json
cur_got=$(jq -c '.mcpServers' "$cur_mcp" 2>&1) || fail "cursor mcp: $cur_mcp does not parse: $cur_got"
[ "$cur_got" = '{"linear":{"url":"https://mcp.linear.app/mcp"},"grafana":{"url":"https://mcp.grafana.com/mcp"},"notion":{"url":"https://mcp.notion.com/mcp"},"wiz":{"url":"https://mcp.app.wiz.io"}}' ] \
  || fail "cursor mcp: the servers are $cur_got"
[ "$(jq -c 'keys' "$cur_mcp")" = '["mcpServers"]' ] || fail "cursor mcp: $cur_mcp holds more than mcpServers: $(jq -c 'keys' "$cur_mcp")"
ok "cursor mcp"

# merge-cursor-config in a temp HOME, with jq's own directory on PATH for the
# reason setup-claude gives. The managed folder is a temp one too, absent until
# a case writes it, so no run reads this Mac's.
cur=$tmp_home/cursor
mkdir -p "$cur"
cur_cfg=$cur/home/.config/cursor/cli-config.json
mcc_run() { # $1: the directory whose jq the merge uses, $2: the fragment
  HOME=$cur/home PATH=$1:/usr/bin:/bin MERGE_CURSOR_MANAGED_DIR=$cur/managed \
    "$root/bin/merge-cursor-config" "$2" >/dev/null 2>"$cur/err"
}

# A fresh Mac gets the fragment and nothing else.
rm -rf "$cur/home"
mcc_run "$cc_jq_dir" "$cur_frag" || fail "merge-cursor-config on a fresh Mac exited nonzero: $(cat "$cur/err")"
[ "$(jq -cS . "$cur_cfg")" = "$(jq -cS . "$cur_frag")" ] \
  || fail "merge-cursor-config on a fresh Mac wrote: $(cat "$cur_cfg")"

# The Mac's own keys survive, and a fragment key replaces the Mac's value
# whole. The permission lists only grow: the Mac's entries keep their place, an
# entry it has is not added twice, and a list the fragment lacks stays as it is.
printf '%s\n' '{"model": "mine", "approvalMode": "allowlist", "display": {"mode": "zen", "hints": true}, "permissions": {"allow": ["Shell(ls)"], "deny": ["Read(mine)", "Read(.env)"], "ask": ["Shell(mine)"]}}' \
  >"$cur_cfg"
printf '%s\n' '{"approvalMode": "auto-review", "display": {"mode": "full"}, "permissions": {"allow": ["Shell(git)", "Shell(ls)"], "deny": ["Read(.env)", "Write(x)"]}}' \
  >"$cur/lists.json"
mcc_run "$cc_jq_dir" "$cur/lists.json" || fail "merge-cursor-config on a Mac's file exited nonzero: $(cat "$cur/err")"
[ "$(jq -c . "$cur_cfg")" = '{"model":"mine","approvalMode":"auto-review","display":{"mode":"full"},"permissions":{"allow":["Shell(ls)","Shell(git)"],"deny":["Read(mine)","Read(.env)","Write(x)"],"ask":["Shell(mine)"]}}' ] \
  || fail "merge-cursor-config on a Mac's file wrote: $(jq -c . "$cur_cfg")"

# A second run changes nothing, so the file is not rewritten under a running
# Cursor CLI.
cur_before=$(stat -f "%i %m" "$cur_cfg")
sleep 1
mcc_run "$cc_jq_dir" "$cur/lists.json" || fail "merge-cursor-config's second run exited nonzero: $(cat "$cur/err")"
[ "$(stat -f "%i %m" "$cur_cfg")" = "$cur_before" ] || fail "merge-cursor-config rewrote an unchanged file"

# A run that changes the file keeps its mode and inode, for the reason
# setup-claude:work gives.
chmod 640 "$cur_cfg"
cur_inode=$(stat -f %i "$cur_cfg")
mcc_run "$cc_jq_dir" "$cur_frag" || fail "merge-cursor-config's changing run exited nonzero: $(cat "$cur/err")"
[ "$(jq -r .approvalMode "$cur_cfg")" = auto-review ] && [ "$(jq -r .channel "$cur_cfg")" = static ] \
  || fail "merge-cursor-config's changing run wrote: $(jq -c . "$cur_cfg")"
[ "$(stat -f %Lp "$cur_cfg")" = 640 ] || fail "merge-cursor-config changed the file's mode to $(stat -f %Lp "$cur_cfg")"
[ "$(stat -f %i "$cur_cfg")" = "$cur_inode" ] || fail "merge-cursor-config replaced the file instead of writing it in place"
ok "merge-cursor-config"

# Each bad input fails before the script creates anything, with
# merge-claude-settings' messages, so a fresh HOME stays empty.
mcc_fails() { # $1: what the input is, $2: the jq directory, $3: the fragment
  rm -rf "$cur/home"
  mkdir -p "$cur/home"
  mcc_run "$2" "$3" && fail "merge-cursor-config merged $1"
  [ -z "$(ls -A "$cur/home")" ] || fail "merge-cursor-config wrote into HOME on $1: $(find "$cur/home")"
}
mcc_fails "a missing fragment" "$cc_jq_dir" "$cur/missing.json"
[ "$(cat "$cur/err")" = "merge-cursor-config: $cur/missing.json is missing" ] \
  || fail "merge-cursor-config on a missing fragment said: $(cat "$cur/err")"
mcc_fails "a fragment that is not JSON" "$cc_jq_dir" "$cc/broken.json"
case $(cat "$cur/err") in
  *"$cc/broken.json does not parse as a JSON object: jq: parse error"*) ;;
  *) fail "merge-cursor-config on a fragment that is not JSON said: $(cat "$cur/err")" ;;
esac
mcc_fails "a fragment that is an array" "$cc_jq_dir" "$cc/array.json"
[ "$(cat "$cur/err")" = "merge-cursor-config: $cc/array.json does not parse as a JSON object" ] \
  || fail "merge-cursor-config on an array fragment said: $(cat "$cur/err")"
mcc_fails "with a jq that cannot run" "$cc/badjq" "$cur_frag"
case $(cat "$cur/err") in
  *"jq stub cannot run"*) ;;
  *) fail "merge-cursor-config hid jq's own error: $(cat "$cur/err")" ;;
esac
ok "merge-cursor-config errors"

# The denies Cursor CLI can't read from ~/.claude/settings.json itself. It reads
# Bash() and ~- or /-anchored Read() there, so those are skipped. A pipe into a
# shell never matches, because Cursor CLI checks each command of a pipeline on
# its own, so it becomes a deny on that shell run with no arguments. Asks and
# allows are never read.
rm -rf "$cur/home" "$cur/managed"
mkdir -p "$cur/home/.claude" "$cur/home/.config/cursor"
printf '%s\n' '{"permissions": {"allow": ["Bash(ls)"], "ask": ["Bash(git push *)"], "deny": [
  "Bash(git push --force *)", "Bash(* | bash)", "Bash(* | sh)", "Bash(* | zsh)",
  "Read(~/.ssh/**)", "Read(/etc/master.passwd)", "Read(.env)",
  "Edit(~/.aws/**)", "Edit(secrets/**)",
  "mcp__claude_ai_Linear__DeleteCustomer", "mcp__claude_ai_Grafana_Cloud__query_azure_log_analytics",
  "mcp__claude_ai_Notion__notion-calendar-*", "mcp__claude_ai_Slack__slack_add_reaction", "ReportFindings"]}}' \
  >"$cur/home/.claude/settings.json"
printf '%s\n' '{"permissions": {"allow": ["Shell(ls)"], "deny": ["Read(mine)"]}}' >"$cur_cfg"
mcc_run "$cc_jq_dir" "$cur_frag" || fail "merge-cursor-config with Claude denies exited nonzero: $(cat "$cur/err")"
[ "$(jq -c .permissions "$cur_cfg")" = '{"allow":["Shell(ls)","Write(~/projects/**/*.worktrees/**)"],"deny":["Read(mine)","Shell(bash:)","Shell(sh:)","Shell(zsh:)","Read(**/.env)","Write(~/.aws/**)","Write(**/secrets/**)","Mcp(linear:DeleteCustomer)","Mcp(grafana:query_azure_log_analytics)","Mcp(notion:notion-calendar-*)"]}' ] \
  || fail "merge-cursor-config translated the Claude denies to: $(jq -c .permissions "$cur_cfg")"
# An Mcp() deny binds only under the key mcp.json gives its server. The sample
# above names every connector the merge translates.
cur_got=$(jq -r --slurpfile mcp "$cur_mcp" '.permissions.deny[] | capture("^Mcp\\((?<k>[^:]+):").k
  | select(. as $k | $mcp[0].mcpServers | has($k) | not)' "$cur_cfg")
[ -z "$cur_got" ] || fail "merge-cursor-config writes Mcp() denies for $(echo $cur_got), which mcp.json has no server for"
ok "merge-cursor-config claude denies"

# The managed Claude settings: the main file and every .json in the drop-in
# folder, deny only. Cursor CLI reads none of them, so Bash() and anchored
# Read() are copied as they are. An entry that is already there, or that two
# sources share, goes in once.
mkdir -p "$cur/managed/managed-settings.d"
printf '%s\n' '{"permissions": {"allow": ["Bash(ls)"], "deny": ["Bash(curl *)", "Read(~/.sample/config)", "Read(.env)", "Edit(~/.sample/config)"]}}' \
  >"$cur/managed/managed-settings.json"
printf '%s\n' '{"permissions": {"deny": ["mcp__claude_ai_Notion__notion-create-pages", "Read(sample.key)"]}}' \
  >"$cur/managed/managed-settings.d/a.json"
printf '%s\n' '{"env": {}}' >"$cur/managed/managed-settings.d/b.json"
printf '%s\n' 'not json, and not read' >"$cur/managed/managed-settings.d/notes.txt"
mcc_run "$cc_jq_dir" "$cur_frag" || fail "merge-cursor-config with managed denies exited nonzero: $(cat "$cur/err")"
[ "$(jq -c .permissions "$cur_cfg")" = '{"allow":["Shell(ls)","Write(~/projects/**/*.worktrees/**)"],"deny":["Read(mine)","Shell(bash:)","Shell(sh:)","Shell(zsh:)","Read(**/.env)","Write(~/.aws/**)","Write(**/secrets/**)","Mcp(linear:DeleteCustomer)","Mcp(grafana:query_azure_log_analytics)","Mcp(notion:notion-calendar-*)","Bash(curl *)","Read(~/.sample/config)","Write(~/.sample/config)","Mcp(notion:notion-create-pages)","Read(**/sample.key)"]}' ] \
  || fail "merge-cursor-config translated the managed denies to: $(jq -c .permissions "$cur_cfg")"

# A managed file that does not parse fails the run before it writes.
printf '{' >"$cur/managed/managed-settings.d/c.json"
cur_kept=$(cat "$cur_cfg")
mcc_run "$cc_jq_dir" "$cur_frag" && fail "merge-cursor-config merged with a managed file that does not parse"
case $(cat "$cur/err") in
  *"merge-cursor-config: $cur/managed/managed-settings.d/c.json could not be read"*) ;;
  *) fail "merge-cursor-config on a managed file that does not parse said: $(cat "$cur/err")" ;;
esac
[ "$(cat "$cur_cfg")" = "$cur_kept" ] || fail "merge-cursor-config wrote with a managed file that does not parse"
rm -rf "$cur/managed"
ok "merge-cursor-config managed denies"

# A deny in a form the script does not know, or for a connector its table
# lacks, fails before anything is written and names the entry.
mcc_unknown() { # $1: the deny, $2: what the message must say
  rm -rf "$cur/home"
  mkdir -p "$cur/home/.claude"
  jq -n --arg d "$1" '{permissions: {deny: ["Read(.env)", $d]}}' >"$cur/home/.claude/settings.json"
  mcc_run "$cc_jq_dir" "$cur_frag" && fail "merge-cursor-config merged the deny $1"
  [ -e "$cur/home/.config" ] && fail "merge-cursor-config wrote into HOME on the deny $1: $(find "$cur/home/.config")"
  [ "$(cat "$cur/err")" = "merge-cursor-config: $cur/home/.claude/settings.json denies $1, $2" ] \
    || fail "merge-cursor-config on the deny $1 said: $(cat "$cur/err")"
}
mcc_unknown "WebFetch(domain:example.com)" "a form this script does not translate"
mcc_unknown "mcp__claude_ai_Gmail__send_email" "whose connector Gmail has no Cursor CLI key"
ok "merge-cursor-config unknown denies"

# Cursor CLI itself reads the merged file and keeps its updater off. It reads
# $XDG_CONFIG_HOME/cursor, or ~/.cursor when that is unset, so both point into
# the temp HOME. It rewrites the file with its defaults, so this runs last.
if cur_agent=$(command -v cursor-agent); then
  rm -rf "$cur/home"
  mcc_run "$cc_jq_dir" "$cur_frag" || fail "merge-cursor-config before cursor-agent about exited nonzero: $(cat "$cur/err")"
  cur_about=$(HOME=$cur/home XDG_CONFIG_HOME=$cur/home/.config "$cur_agent" about 2>&1) \
    || fail "cursor-agent about exited nonzero: $cur_about"
  printf '%s\n' "$cur_about" | grep -qE '^Latest +disabled$' \
    || fail "cursor-agent about with the merged config did not show its updater off: $cur_about"
  ok "cursor-agent updater off"
else
  printf 'skip cursor-agent updater off: cursor-agent is not on PATH\n'
fi

# check-cursor in a temp HOME. A brew stub names a temp prefix, and the
# cursor-agent stub in its bin plays the cask's link.
chk=$tmp_home/check-cursor
chk_prefix=$chk/prefix
mkdir -p "$chk/brew" "$chk_prefix/bin" "$chk/other"
printf '#!/bin/sh\n[ "$*" = --prefix ] && echo "%s"\n' "$chk_prefix" >"$chk/brew/brew"
printf '#!/bin/sh\necho "${CURSOR_STUB_VERSION:-2026.12.15-stub}"\n' >"$chk_prefix/bin/cursor-agent"
cp "$chk_prefix/bin/cursor-agent" "$chk/other/cursor-agent"
chmod +x "$chk/brew/brew" "$chk_prefix/bin/cursor-agent" "$chk/other/cursor-agent"
chk_cask=$chk/brew:$chk_prefix/bin
# jq alone, because its directory may hold this Mac's own cursor-agent.
mkdir -p "$chk/jq"
ln -s "$cc_jq" "$chk/jq/jq"
chk_cfg=$chk/home/.config/cursor/cli-config.json
chk_home() { # $1: the privacy mode as JSON, or empty for none
  rm -rf "$chk/home"
  mkdir -p "$chk/home/.config/cursor"
  if [ -n "$1" ]; then
    printf '{"channel": "static", "privacyCache": {"privacyMode": %s}}\n' "$1" >"$chk_cfg"
  else
    printf '{"channel": "static"}\n' >"$chk_cfg"
  fi
}
chk_run() { # $1: the PATH before jq's and the system's
  HOME=$chk/home PATH=$1:$chk/jq:/usr/bin:/bin "$root/bin/check-cursor" >"$chk/out" 2>"$chk/err"
}
for mode in 1 2; do
  chk_home "$mode"
  chk_run "$chk_cask" || fail "check-cursor failed on privacy mode $mode: $(cat "$chk/err")"
  [ -s "$chk/err" ] && fail "check-cursor on privacy mode $mode said: $(cat "$chk/err")"
done
chk_home 3
chk_run "$chk_cask" && fail "check-cursor passed privacy mode 3"
[ "$(cat "$chk/err")" = "check-cursor: $chk_cfg has privacy mode 3, not 1 or 2" ] \
  || fail "check-cursor on privacy mode 3 said: $(cat "$chk/err")"
# Before the first sign-in Cursor CLI has cached no mode, so the check only warns.
chk_home ""
chk_run "$chk_cask" || fail "check-cursor failed on a config with no privacy mode: $(cat "$chk/err")"
[ "$(cat "$chk/err")" = "check-cursor: warning: $chk_cfg has no privacy mode yet. Run cursor-agent login from a terminal, pick the team in the browser, then run mise run setup-cursor." ] \
  || fail "check-cursor on a config with no privacy mode said: $(cat "$chk/err")"
rm -f "$chk_cfg"
chk_run "$chk_cask" || fail "check-cursor failed with no config: $(cat "$chk/err")"
grep -q 'has no privacy mode yet' "$chk/err" || fail "check-cursor with no config said: $(cat "$chk/err")"
# A self-update installs into ~/.local/bin, and either name there shadows the
# cask, even while it is not first on PATH.
for shadow in agent cursor-agent; do
  chk_home 2
  mkdir -p "$chk/home/.local/bin"
  ln -s "$chk/missing" "$chk/home/.local/bin/$shadow"
  chk_run "$chk_cask" && fail "check-cursor passed with ~/.local/bin/$shadow"
  [ "$(cat "$chk/err")" = "check-cursor: $chk/home/.local/bin/$shadow exists, so a self-update shadows the cask" ] \
    || fail "check-cursor with ~/.local/bin/$shadow said: $(cat "$chk/err")"
done
chk_home 2
chk_run "$chk/other:$chk_cask" && fail "check-cursor passed with another cursor-agent first on PATH"
[ "$(cat "$chk/err")" = "check-cursor: cursor-agent is $chk/other/cursor-agent, not the cask's link $chk_prefix/bin/cursor-agent" ] \
  || fail "check-cursor with another cursor-agent first on PATH said: $(cat "$chk/err")"
chk_run "$chk/brew" && fail "check-cursor passed with no cursor-agent on PATH"
[ "$(cat "$chk/err")" = "check-cursor: cursor-agent is not on PATH" ] \
  || fail "check-cursor with no cursor-agent on PATH said: $(cat "$chk/err")"
ok "check-cursor"

# setup-cursor's run text, run as mise runs it, against the same stubs. A
# fresh HOME gets the fragment, then the check warns on the missing mode.
chk_setup=$(yq -p toml -o json mise.work.toml | yq -r '.tasks."setup-cursor".run // ""' | sed "s|{{ config_root }}|$root|g")
[ -n "$chk_setup" ] || fail "setup-cursor: mise.work.toml has no run text for it"
chk_setup_run() {
  HOME=$chk/home PATH=$chk_cask:$chk/jq:/usr/bin:/bin MERGE_CURSOR_MANAGED_DIR=$chk/managed \
    sh -o errexit -c "$chk_setup" >"$chk/out" 2>"$chk/err"
}
rm -rf "$chk/home"
mkdir -p "$chk/home"
chk_setup_run || fail "setup-cursor on a fresh HOME failed: $(cat "$chk/err")"
[ "$(jq -c '[.channel, .approvalMode]' "$chk_cfg")" = '["static","auto-review"]' ] \
  || fail "setup-cursor on a fresh HOME wrote: $(cat "$chk_cfg")"
grep -q 'has no privacy mode yet' "$chk/err" || fail "setup-cursor did not run check-cursor after the merge: $(cat "$chk/err")"
chk_home 3
chk_setup_run && fail "setup-cursor passed on privacy mode 3"
ok "setup-cursor"

# The status line script, run with a herdr stub that logs its arguments and
# prints, so output leaking into the status line shows. The token names must
# be the three that herdr's Claude rows render, or a level goes uncolored or
# unshown.
sl=$tmp_home/statusline
mkdir -p "$sl/stubs" "$sl/down"
printf '#!/bin/sh\necho "$*" >>"$SL_LOG"\necho herdr-noise\n' >"$sl/stubs/herdr"
printf '#!/bin/sh\necho "herdr is down" >&2\nexit 1\n' >"$sl/down/herdr"
chmod +x "$sl/stubs/herdr" "$sl/down/herdr"
[ -x home/.claude/statusline.sh ] || fail "home/.claude/statusline.sh is not executable, so Claude Code cannot run it"
[ "$(yq -p toml -o json mise.toml | yq -r '.dotfiles."~/.claude/statusline.sh"')" = home/.claude/statusline.sh ] \
  || fail "mise.toml does not link ~/.claude/statusline.sh, which the shared statusLine runs"
sl_run() { # $1: stub dir, $2: pane id or empty, $3: the JSON Claude Code sends
  : >"$sl/log"
  printf '%s' "$3" | SL_LOG=$sl/log XDG_STATE_HOME=$sl/state HERDR_PANE_ID=$2 PATH=$1:$cc_jq_dir:/usr/bin:/bin home/.claude/statusline.sh
}
sl_want() { # $1: used_percentage, $2: total_input_tokens, $3: expected line, $4: expected herdr arguments
  sl_got=$(sl_run "$sl/stubs" w1:p1 '{"model":{"display_name":"Opus"},"effort":{"level":"high"},"context_window":{"used_percentage":'"$1"',"total_input_tokens":'"$2"',"context_window_size":1000000}}')
  [ "$sl_got" = "$(printf '%b' "$3")" ] || fail "statusline at $1: printed $(printf '%s' "$sl_got" | od -c | head -3)"
  [ "$(cat "$sl/log")" = "pane report-metadata w1:p1 --source user:claude-ctx $4" ] \
    || fail "statusline at $1: called herdr with: $(cat "$sl/log")"
}
# used_percentage counts against the auto-compact window, so it runs ahead of
# tokens/size and picks the color on its own.
sl_want 19.9 150000 'Opus · Effort: high · Context: 150k/1000k' '--token ctx=claude · 19% --clear-token ctx_warn --clear-token ctx_high'
sl_want 20 180499 'Opus · Effort: high · \033[33mContext: 180k/1000k\033[0m' '--clear-token ctx --token ctx_warn=claude · 20% --clear-token ctx_high'
sl_want 35 320500 'Opus · Effort: high · \033[31mContext: 321k/1000k\033[0m' '--clear-token ctx --clear-token ctx_warn --token ctx_high=claude · 35%'
# Null before the first API response: no context part, and the sidebar keeps
# the agent name.
sl_want null 0 'Opus · Effort: high' '--token ctx=claude --clear-token ctx_warn --clear-token ctx_high'
# A model without effort drops that part. Outside herdr nothing is reported,
# and a herdr that fails keeps the line.
sl_bare='{"model":{"display_name":"Haiku"},"context_window":{"used_percentage":7,"total_input_tokens":14000,"context_window_size":200000}}'
[ "$(sl_run "$sl/stubs" "" "$sl_bare")" = "Haiku · Context: 14k/200k" ] || fail "statusline outside herdr printed: $(sl_run "$sl/stubs" "" "$sl_bare")"
[ -s "$sl/log" ] && fail "statusline outside herdr called herdr: $(cat "$sl/log")"
[ "$(sl_run "$sl/down" w1:p1 "$sl_bare" 2>&1)" = "Haiku · Context: 14k/200k" ] \
  || fail "statusline with a failing herdr did not print its line alone"
# A quote in a value stays text, since the script evals jq's @sh output.
[ "$(sl_run "$sl/stubs" "" '{"model":{"display_name":"a'"'"'b $(x)"}}')" = "a'b \$(x)" ] \
  || fail "statusline mangled a model name with a quote in it"
sl_rows=$(yq -p toml -o json config/herdr/config.toml | jq -c '[.ui.sidebar.agents.rows_by_agent.claude[][] | if type == "object" then .token else . end | select(startswith("$ctx"))]')
[ "$sl_rows" = '["$ctx","$ctx_warn","$ctx_high"]' ] \
  || fail "herdr's Claude rows render $sl_rows, not the three tokens statusline.sh reports"
# Idle compaction shows as the cache's expiry, only for a warm one-hour cache
# at or above the token threshold.
sl_exp=$(($(date +%s) + 1800))
sl_at=$(date -r "$sl_exp" +%H:%M)
sl_cache() { # $1: total_input_tokens, $2: prompt_cache JSON, $3: threshold env or empty
  : >"$sl/log"
  printf '%s' '{"model":{"display_name":"Opus"},"context_window":{"used_percentage":10,"total_input_tokens":'"$1"',"context_window_size":1000000},"prompt_cache":'"$2"'}' \
    | SL_LOG=$sl/log XDG_STATE_HOME=$sl/state HERDR_PANE_ID=w1:p1 CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS=$3 PATH=$sl/stubs:$cc_jq_dir:/usr/bin:/bin home/.claude/statusline.sh
}
sl_on='{"warm":true,"ttl":"1h","expires_at":'"$sl_exp"'}'
[ "$(sl_cache 200000 "$sl_on" "")" = "Opus · Context: 200k/1000k · Idle compact: $sl_at" ] \
  || fail "statusline at 200k tokens with a warm 1h cache printed: $(sl_cache 200000 "$sl_on" "")"
[ "$(cat "$sl/log")" = "pane report-metadata w1:p1 --source user:claude-ctx --token ctx=claude · 10% ($sl_at) --clear-token ctx_warn --clear-token ctx_high" ] \
  || fail "statusline reported idle compaction to herdr as: $(cat "$sl/log")"
for sl_case in \
  "199999|$sl_on|" \
  "250000|{\"warm\":true,\"ttl\":\"5m\",\"expires_at\":$sl_exp}|" \
  "250000|{\"warm\":false,\"ttl\":\"1h\",\"expires_at\":null}|" \
  "250000|{\"warm\":true,\"ttl\":\"1h\",\"expires_at\":1}|" \
  "99999|$sl_on|50000"; do
  sl_out=$(sl_cache "${sl_case%%|*}" "$(printf '%s' "$sl_case" | cut -d'|' -f2)" "${sl_case##*|}")
  case $sl_out in *Idle*) fail "statusline showed idle compaction for $sl_case: $sl_out" ;; esac
  grep -q -- '--token ctx=claude · 10% --' "$sl/log" || fail "statusline reported idle compaction to herdr for $sl_case: $(cat "$sl/log")"
done
# The threshold variable lowers the bar to its own value.
case $(sl_cache 150000 "$sl_on" 150000) in *"Idle compact: $sl_at") ;; *) fail "statusline ignored CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS=150000" ;; esac
# The sidebar shows the session cost in cents, under a decimal-comma locale
# too, and none before the first response.
sl_run "$sl/stubs" w1:p1 '{"context_window":{"used_percentage":12},"cost":{"total_cost_usd":1.2345}}' >/dev/null
grep -q -- '--token ctx=claude · 12% · \$1.23 --' "$sl/log" || fail "statusline reported the cost as: $(cat "$sl/log")"
sl_run "$sl/stubs" w1:p1 '{"cost":{"total_cost_usd":0.004}}' >/dev/null
grep -q -- '--token ctx=claude --' "$sl/log" || fail "statusline reported a zero cost: $(cat "$sl/log")"
(export LC_ALL=fi_FI.UTF-8; sl_run "$sl/stubs" w1:p1 '{"cost":{"total_cost_usd":0.07}}' >/dev/null)
grep -q -- '--token ctx=claude · \$0.07 --' "$sl/log" || fail "statusline reported 7 cents as: $(cat "$sl/log")"
ok "claude status line"

# The account's limits pass through a state file to usage.sh, which herdr's
# tab bar runs as a timer for the sidebar. A session without limits keeps the
# last ones, and a window past its reset drops out.
[ -x home/.claude/usage.sh ] || fail "home/.claude/usage.sh is not executable, so herdr's tab bar cannot run it"
[ "$(yq -p toml -o json mise.toml | yq -r '.dotfiles."~/.claude/usage.sh"')" = home/.claude/usage.sh ] \
  || fail "mise.toml does not link ~/.claude/usage.sh, which herdr's tab bar runs"
[ "$(yq -p toml -o json config/herdr/config.toml | jq -r '.ui.tab_bar_right[] | select(.type == "command") | .command')" = "~/.claude/usage.sh --sidebar" ] \
  || fail "herdr's tab bar does not run ~/.claude/usage.sh --sidebar"
yq -p toml -o json config/herdr/config.toml | jq -e '.ui.sidebar.spaces.rows | any(index("$claude_usage"))' >/dev/null \
  || fail "herdr's space rows do not render the claude_usage token usage.sh reports"
# Stubs stand in for the keychain, claude and the endpoint, so the test
# reads no real token. security has no token unless US_TOKEN names one. curl
# logs its arguments and stdin, then answers 200 with US_REPLY, or without it
# US_CODE, default 429, with US_HEAD as the headers.
mkdir -p "$sl/us"
printf '#!/bin/sh\n[ -n "${US_TOKEN:-}" ] || exit 44\nprintf %s "{\\"claudeAiOauth\\":{\\"accessToken\\":\\"$US_TOKEN\\"}}"\n' >"$sl/us/security"
printf '#!/bin/sh\necho "2.1.345 (Claude Code)"\n' >"$sl/us/claude"
cat >"$sl/us/curl" <<'EOF'
#!/bin/sh
echo "$*" >"$US_LOG.args"
cat >"$US_LOG.stdin"
out= head=
while [ $# -gt 0 ]; do
  case $1 in -o) out=$2; shift ;; -D) head=$2; shift ;; esac
  shift
done
if [ -n "${US_REPLY:-}" ]; then
  printf %s "$US_REPLY" >"$out"
  printf 200
else
  printf "${US_HEAD:-}" >"$head"
  printf %s "${US_CODE:-429}"
fi
EOF
chmod +x "$sl/us/security" "$sl/us/claude" "$sl/us/curl"
us_run() { env XDG_STATE_HOME="$sl/state" US_LOG="$sl/us/log" PATH="$sl/us:$cc_jq_dir:/usr/bin:/bin" "$@" home/.claude/usage.sh; }
rm -f "$sl/state/claude-statusline/usage" "$sl/state/claude-statusline/credits"
[ -z "$(us_run)" ] || fail "usage.sh printed without a state file: $(us_run)"
us_5h=$(($(date +%s) + 3600)) us_7d=$(($(date +%s) + 86400))
sl_run "$sl/stubs" "" '{"rate_limits":{"five_hour":{"used_percentage":42.7,"resets_at":'"$us_5h"'},"seven_day":{"used_percentage":18,"resets_at":'"$us_7d"'}}}' >/dev/null
us_want="Claude 5h 42% ($(date -r "$us_5h" +%H:%M)) · 7d 18% ($(LC_ALL=C date -r "$us_7d" +%a))"
[ "$(us_run)" = "$us_want" ] || fail "usage.sh printed: $(us_run)"
sl_run "$sl/stubs" "" '{"model":{"display_name":"Opus"}}' >/dev/null
[ "$(us_run)" = "$us_want" ] || fail "a session without limits replaced the saved ones: $(us_run)"
printf '%s\n' "10 1 18 $us_7d - - - -" >"$sl/state/claude-statusline/usage"
[ "$(us_run)" = "Claude 7d 18% ($(LC_ALL=C date -r "$us_7d" +%a))" ] || fail "usage.sh kept a window past its reset: $(us_run)"
sl_run "$sl/stubs" "" '{"rate_limits":{"spend_limit":{"used_percentage":63,"resets_at":'"$us_7d"'}}}' >/dev/null
[ "$(us_run)" = "Claude spend 63%" ] || fail "usage.sh printed a spend limit without dollars as: $(us_run)"
sl_run "$sl/stubs" "" '{"rate_limits":{"spend_limit":{"used_percentage":63,"resets_at":'"$us_7d"',"used_usd":314.12,"limit_usd":500}}}' >/dev/null
[ "$(us_run)" = 'Claude $314/$500' ] || fail "usage.sh printed a spend limit as: $(us_run)"
printf '%s\n' '$(x) 1' >"$sl/state/claude-statusline/usage"
[ -z "$(us_run)" ] || fail "usage.sh printed a malformed state file: $(us_run)"
# The usage credits come from the endpoint, with the token on curl's stdin
# and never in its arguments. A cache under 5 minutes old skips the fetch, so
# does one no session has been active since, and a failed fetch keeps the
# cache marked stale and backs off.
us_cr=$sl/state/claude-statusline/credits us_bo=$sl/state/claude-statusline/fetch
us_act=$sl/state/claude-statusline/active
rm -f "$us_act"
sl_run "$sl/stubs" "" '{"model":{"display_name":"Opus"}}' >/dev/null
[ -e "$us_act" ] || fail "statusline.sh did not mark a session active for usage.sh"
us_lock=$sl/state/claude-statusline/fetch.lock
us_ok='{"extra_usage":{"is_enabled":true,"monthly_limit":380000,"used_credits":164667.0,"utilization":43.33}}'
rm -f "$sl/us/log.args" "$us_bo"
[ "$(us_run US_TOKEN=tok-123 US_REPLY="$us_ok")" = 'Claude $1,646 / $3,800 (43%)' ] \
  || fail "usage.sh printed the credits as: $(cat "$us_cr" 2>&1)"
grep -q -- '-H @-' "$sl/us/log.args" && ! grep -q tok-123 "$sl/us/log.args" \
  || fail "usage.sh passed the token to curl as: $(cat "$sl/us/log.args")"
grep -qx 'Authorization: Bearer tok-123' "$sl/us/log.stdin" || fail "curl got no token on stdin: $(cat "$sl/us/log.stdin")"
grep -qx 'User-Agent: claude-code/2.1.345' "$sl/us/log.stdin" || fail "curl sent no Claude Code User-Agent: $(cat "$sl/us/log.stdin")"
[ -e "$us_bo" ] || [ -e "$us_lock" ] && fail "a good fetch left a backoff or the lock behind"
rm -f "$sl/us/log.args"
printf '%s\n' "$(($(date +%s) - 240)) \$1 / \$2 (50%)" >"$us_cr"
[ "$(us_run US_TOKEN=tok-123 US_REPLY="$us_ok")" = 'Claude $1 / $2 (50%)' ] || fail "usage.sh lost a fresh cache"
[ -e "$sl/us/log.args" ] && fail "usage.sh fetched again within 5 minutes"
# A 429 starts a 5-minute backoff, the next doubles it, and a longer
# Retry-After wins.
printf '%s\n' "$(($(date +%s) - 360)) \$1 / \$2 (50%)" >"$us_cr"
[ "$(us_run US_TOKEN=tok-123)" = 'Claude $1 / $2 (50%) (stale)' ] || fail "a failed fetch dropped the cache: $(us_run US_TOKEN=tok-123)"
[ -e "$sl/us/log.args" ] || fail "usage.sh did not fetch with a cache 6 minutes old"
read -r us_next us_wait <"$us_bo"
[ "$us_wait" = 300 ] && [ "$us_next" -gt "$(date +%s)" ] || fail "a 429 backed off as: $(cat "$us_bo")"
rm -f "$sl/us/log.args"
us_run US_TOKEN=tok-123 >/dev/null
[ -e "$sl/us/log.args" ] && fail "usage.sh fetched during its backoff"
printf '%s\n' "$(($(date +%s) - 1)) 300" >"$us_bo"
us_run US_TOKEN=tok-123 >/dev/null
[ "$(cut -d' ' -f2 "$us_bo")" = 600 ] || fail "a second 429 backed off as: $(cat "$us_bo")"
printf '%s\n' "$(($(date +%s) - 1)) 3600" >"$us_bo"
us_run US_TOKEN=tok-123 >/dev/null
[ "$(cut -d' ' -f2 "$us_bo")" = 3600 ] || fail "the backoff grew past an hour: $(cat "$us_bo")"
printf '%s\n' "$(($(date +%s) - 1)) 300" >"$us_bo"
us_run US_TOKEN=tok-123 US_HEAD='HTTP/2 429\r\nretry-after: 7200\r\n\r\n' >/dev/null
[ "$(cut -d' ' -f2 "$us_bo")" = 7200 ] || fail "usage.sh ignored Retry-After: $(cat "$us_bo")"
printf '%s\n' "$(($(date +%s) - 1)) 300" >"$us_bo"
us_run US_TOKEN=tok-123 US_REPLY="$us_ok" >/dev/null
[ -e "$us_bo" ] && fail "a good fetch kept the backoff: $(cat "$us_bo")"
# A held lock skips the fetch, and one over a minute old goes.
printf '%s\n' "$(($(date +%s) - 360)) \$1 / \$2 (50%)" >"$us_cr"
mkdir "$us_lock"
rm -f "$sl/us/log.args"
us_run US_TOKEN=tok-123 US_REPLY="$us_ok" >/dev/null
[ -e "$sl/us/log.args" ] && fail "usage.sh fetched while another run held the lock"
[ -d "$us_lock" ] || fail "usage.sh took a fresh lock from another run"
touch -t "$(date -r $(($(date +%s) - 120)) +%Y%m%d%H%M.%S)" "$us_lock"
us_run US_TOKEN=tok-123 US_REPLY="$us_ok" >/dev/null
[ -d "$us_lock" ] && fail "usage.sh kept a lock 2 minutes old"
# A cache no session has been active since stays, however old, and only a
# failed fetch marks it stale.
printf '%s\n' "$(($(date +%s) - 1000)) \$1 / \$2 (50%)" >"$us_cr"
touch -t "$(date -r $(($(date +%s) - 2000)) +%Y%m%d%H%M.%S)" "$us_act"
rm -f "$sl/us/log.args" "$us_bo"
[ "$(us_run US_TOKEN=tok-123 US_REPLY="$us_ok")" = 'Claude $1 / $2 (50%)' ] || fail "usage.sh printed an idle cache as: $(us_run)"
[ -e "$sl/us/log.args" ] && fail "usage.sh fetched while every session was idle"
touch "$us_act"
rm -f "$us_cr" "$us_bo"
[ -z "$(us_run US_TOKEN=tok-123 US_REPLY='{"extra_usage":{"is_enabled":false}}')" ] || fail "usage.sh printed disabled credits"
[ -e "$us_bo" ] && fail "disabled credits started a backoff"
rm -f "$sl/us/log.args"
us_run US_TOKEN=tok-123 US_REPLY="$us_ok" >/dev/null
[ -e "$sl/us/log.args" ] && fail "usage.sh fetched again within 5 minutes of disabled credits"
rm -f "$us_cr" "$us_bo"
[ -z "$(us_run US_TOKEN=tok-123 US_REPLY='<html>')" ] || fail "usage.sh printed a reply that is not JSON"
[ -e "$us_bo" ] || fail "a reply that is not JSON started no backoff"
rm -f "$us_bo"
# --sidebar prints nothing and reports the text to the first workspace, or
# clears it there when there is none.
printf '#!/bin/sh\nif [ "$1 $2" = "workspace list" ]; then printf %%s "$US_WS"; else echo "$*" >>"$US_LOG.herdr"; fi\necho herdr-noise >&2\n' >"$sl/us/herdr"
chmod +x "$sl/us/herdr"
us_ws='{"result":{"workspaces":[{"number":2,"workspace_id":"w2"},{"number":1,"workspace_id":"w9"}]}}'
printf '%s\n' "$(date +%s) \$1 / \$2 (50%)" >"$us_cr"
rm -f "$sl/us/log.herdr"
us_side=$(env XDG_STATE_HOME="$sl/state" US_LOG="$sl/us/log" US_WS="$us_ws" PATH="$sl/us:$cc_jq_dir:/usr/bin:/bin" home/.claude/usage.sh --sidebar 2>&1)
[ -z "$us_side" ] || fail "usage.sh --sidebar printed: $us_side"
[ "$(cat "$sl/us/log.herdr")" = 'workspace report-metadata w9 --source user:claude-usage --ttl-ms 30000 --token claude_usage=Claude $1 / $2 (50%)' ] \
  || fail "usage.sh --sidebar reported: $(cat "$sl/us/log.herdr")"
rm -f "$us_cr" "$sl/us/log.herdr"
env XDG_STATE_HOME="$sl/state" US_LOG="$sl/us/log" US_WS="$us_ws" PATH="$sl/us:$cc_jq_dir:/usr/bin:/bin" home/.claude/usage.sh --sidebar >/dev/null 2>&1
[ "$(cat "$sl/us/log.herdr")" = 'workspace report-metadata w9 --source user:claude-usage --ttl-ms 30000 --clear-token claude_usage' ] \
  || fail "usage.sh --sidebar with nothing known reported: $(cat "$sl/us/log.herdr")"
ok "claude usage in herdr's sidebar"

# pi's settings. The provider and model are the pair that decides whether a
# fresh Mac's first `pi` opens on a working model or on a login error, so both
# are asserted by name; they flip together the day there is a ChatGPT
# subscription. The pinned source is the whole point of tracking `packages`:
# someone else's skills land on this machine only when the tag here moves.
#
# `enableInstallTelemetry` is asserted although nothing in this repo sets it by
# hand, because pi writes this file itself from /settings and a toggle there
# would put the vendor ping back with nothing else to notice it.
# `defaultThinkingLevel` is deliberately left out for the mirror-image reason:
# changing it from /thinking is ordinary use and should not turn this red.
#
# The three empty arrays are load-bearing and read backwards. In pi 0.85.1 an
# absent key loads everything that type; an empty array is the only way to say
# none (`applyPackageFilter`, "Empty array explicitly disables all resources of
# this type"). Dropping them would install a third party's extensions, which are
# executable, on the next bootstrap.
probe_yaml "pi settings" home/.pi/agent/settings.json '{
  "theme": "Tokyo Night",
  "defaultProvider": "openai",
  "defaultModel": "gpt-5.6-terra",
  "enableInstallTelemetry": false,
  "packages.0.source": "git:github.com/mattpocock/skills@v1.2.3",
  "packages.0.extensions": [],
  "packages.0.prompts": [],
  "packages.0.themes": []
}'

# The same pinned source, twice: `setup-agents:pi` installs it and these
# settings declare it. Bumping one and not the other leaves pi loading skills it
# was not told about, which is the thing the pin exists to prevent.
SRC=$(printf '%s' "$global_personal_json" | yq -r '.tasks."setup-agents:pi".run') \
WANT=$(yq -p yaml -o json home/.pi/agent/settings.json | yq -r '.packages[0].source') \
python3 - <<'PISRC' || fail "pi skills pin"
import sys, os, re

run = os.environ["SRC"]
want = os.environ["WANT"]
installed = re.findall(r"^\s*pi install (\S+)", run, flags=re.M)
if installed != [want]:
    print(f"  setup-agents:pi runs `pi install` on {installed}, but pi's settings "
          f"pin {want!r}", file=sys.stderr)
    sys.exit(1)
PISRC
ok "pi skills pin"

# The clean filter, asserted where it actually runs rather than in the worktree.
# Reading this file for the absence of lastChangelogVersion would be red forever
# on any machine that uses pi: ~/.pi/agent/settings.json is a symlink to it, pi
# writes the key through the link on every update, and the filter strips it on
# commit without touching the worktree. So the key comes back and stays.
#
# What matters is the filter working, so that is what is asserted: the
# attribute is still wired in .gitattributes, and the blob git stored carries no
# key. Before the first commit of this file there is no blob, which is the one
# case that has nothing to say rather than something to hide.
if git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
  attr=$(git -C "$root" check-attr filter -- home/.pi/agent/settings.json)
  case "$attr" in
    *": filter: pi-settings") ;;
    *) fail "pi clean filter: .gitattributes no longer names the filter for pi's settings ($attr)" ;;
  esac
  # Repo-local by design: a --global write would land in the tracked git config.
  # [tasks.bootstrap] registers it, so a clone that has not bootstrapped yet is
  # a warning and not a failure, the way ~/.gitconfig is above.
  if [ -z "$(git -C "$root" config --get filter.pi-settings.clean || true)" ]; then
    printf 'warn filter.pi-settings.clean is not registered in this clone; run mise run bootstrap\n'
  fi
  if git -C "$root" cat-file -e HEAD:home/.pi/agent/settings.json 2>/dev/null; then
    git -C "$root" show HEAD:home/.pi/agent/settings.json \
      | python3 -c 'import json,sys; sys.exit(1 if "lastChangelogVersion" in json.load(sys.stdin) else 0)' \
      || fail "pi clean filter: the committed settings carry lastChangelogVersion"
  else
    printf 'skip pi clean filter blob: pi settings are not committed yet\n'
  fi
  ok "pi clean filter"
else
  printf 'skip pi clean filter: not a git checkout\n'
fi

# pi's theme, vendored byte-for-byte from folke/tokyonight.nvim at
# extras/pi/tokyonight_night.json and owned from here on. No refresh task: a
# colour file has no upstream fixes worth chasing.
#
# The name is "Tokyo Night", not the file's stem. pi registers a custom theme
# under the `name` inside the JSON and ignores the filename, so the settings key
# has to carry that string; upstream names only the other three variants after
# themselves. The two are asserted equal below, which is the assertion that
# actually decides whether pi opens themed or on its default.
#
# userMessageBg is what separates Night from Storm and Moon, and bashMode is the
# last key in the file, so a truncated fetch cannot pass. The repo has shipped a
# theme through a markdown converter with every glyph dropped once already.
probe_yaml "pi theme" home/.pi/agent/themes/tokyonight_night.json '{
  "name": "Tokyo Night",
  "colors.accent": "#7aa2f7",
  "colors.userMessageBg": "#16161e",
  "colors.bashMode": "#ff9e64"
}'

# The count and the cross-file link, neither of which probe_yaml can say. The
# names are pi 0.85.1's own required set out of modes/interactive/theme/
# theme-json.js; a theme missing one loads as an error, not a fallback. Names
# rather than a count, so a misspelled token cannot pass by keeping the total
# right, and the five pi marks optional are allowed rather than demanded.
SETTINGS=$(yq -p yaml -o json home/.pi/agent/settings.json) \
THEME=$(yq -p yaml -o json home/.pi/agent/themes/tokyonight_night.json) \
python3 - <<'PITHEME' || fail "pi theme tokens"
import sys, os, json

REQUIRED = set("""
accent border borderAccent borderMuted success error warning muted dim text
thinkingText selectedBg userMessageBg userMessageText customMessageBg
customMessageText customMessageLabel toolPendingBg toolSuccessBg toolErrorBg
toolTitle toolOutput mdHeading mdLink mdLinkUrl mdCode mdCodeBlock
mdCodeBlockBorder mdQuote mdQuoteBorder mdHr mdListBullet toolDiffAdded
toolDiffRemoved toolDiffContext syntaxComment syntaxKeyword syntaxFunction
syntaxVariable syntaxString syntaxNumber syntaxType syntaxOperator
syntaxPunctuation thinkingOff thinkingMinimal thinkingLow thinkingMedium
thinkingHigh thinkingXhigh bashMode
""".split())
OPTIONAL = {"scrollbarTrack", "scrollbarThumb", "searchMatchBg",
            "searchMatchText", "thinkingMax"}

theme = json.loads(os.environ["THEME"])
settings = json.loads(os.environ["SETTINGS"])
errs = []

got = set(theme.get("colors", {}))
for name in sorted(REQUIRED - got):
    errs.append(f"the theme is missing the required colour token {name}")
# Anything pi does not know is a typo in a required name or a token from a
# newer pi, and either way the file stopped being the port that was vendored.
for name in sorted(got - REQUIRED - OPTIONAL):
    errs.append(f"the theme carries {name}, which pi 0.85.1 does not define")

want = settings.get("theme")
if want != theme.get("name"):
    errs.append(f"settings ask for theme {want!r}, but the tracked theme is named "
                f"{theme.get('name')!r}; pi resolves by name and would fall back")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PITHEME
ok "pi theme tokens"

# The bridge extension names three strings it does not own: two pi event names
# and herdr's event channel. Rename any of them upstream and the file still
# loads, still parses and quietly does nothing, which is the one failure that
# reading the file can never catch. So read them back out of the installed pi
# and the installed herdr. Proving it really emits needs a pi TUI inside a herdr
# pane, which a shell script cannot stand up; that half is verified by hand.
# The manifest shape probe already fails on a [dotfiles] source that is gone,
# so this one only has to care about what is inside the file.
bridge=home/.pi/agent/extensions/herdr-blocked-bridge.ts
for name in ui_prompt_start ui_prompt_end herdr:blocked; do
  grep -q "$name" "$bridge" || fail "$bridge names no $name"
done

if command -v pi >/dev/null 2>&1; then
  # The bin is a shim several symlinks deep; the package root is what holds the
  # compiled event names, and it is whatever the shim finally resolves into.
  pi_bin=$(readlink -f "$(command -v pi)" 2>/dev/null) || pi_bin=
  pi_root=${pi_bin%/dist/*}
  if [ -n "$pi_bin" ] && [ -d "$pi_root/dist/core" ]; then
    for name in ui_prompt_start ui_prompt_end; do
      grep -rq "$name" "$pi_root/dist/core" \
        || fail "the installed pi emits no $name, so the bridge would load and do nothing"
    done
    ok "pi blocked bridge names"
  else
    printf 'skip pi blocked bridge names: no package root under %s\n' "$(command -v pi)"
  fi
else
  printf 'skip pi blocked bridge names: pi is not on PATH\n'
fi

# An overlay's tools exist only where the overlay loads. MISE_ENV is the
# documented switch, and miserc.toml is what install.sh actually writes;
# that file sets MISE_ENV for mise itself and is invisible as a variable
# here, so both are consulted.
env_loads() {
  case "${MISE_ENV:-}" in *"$1"*) return 0 ;; esac
  grep -qs "^env *=.*\"$1\"" "${XDG_CONFIG_HOME:-$HOME/.config}/mise/miserc.toml"
}
# herdr runs on every Mac. A leftover mise shim can still be on PATH and fail
# on every call, so the checks below ask whether herdr runs, not whether it
# is found.
herdr_runs() { herdr --version >/dev/null 2>&1; }

# herdr's own pi extension is the listener on the other end. It is
# herdr-managed and untracked, so the only honest source for the channel name
# is what `herdr integration install pi` writes. Into $tmp_home, which the trap
# above already cleans up, and it refuses a HOME with no extensions directory.
# A Mac without pi never runs that install, so it has nothing to check.
if ! command -v pi >/dev/null 2>&1; then
  printf 'skip herdr blocked listener: pi is not on PATH\n'
elif herdr_runs; then
  herdr_pi=$tmp_home/herdr-pi
  mkdir -p "$herdr_pi/.pi/agent/extensions"
  if HOME=$herdr_pi herdr integration install pi >/dev/null 2>&1; then
    grep -rq "herdr:blocked" "$herdr_pi/.pi/agent/extensions" \
      || fail "the installed herdr listens for no herdr:blocked, so the bridge would emit into nothing"
    ok "herdr blocked listener"
  else
    printf 'skip herdr blocked listener: herdr integration install pi failed here\n'
  fi
else
  printf 'skip herdr blocked listener: herdr does not run here\n'
fi

# herdr's config, validated by herdr rather than by this script. `config check`
# has no path argument and reads $XDG_CONFIG_HOME/herdr/config.toml, so the
# tracked file is reached through a temp XDG root holding a symlink to it.
# Inside $tmp_home, so the trap above already cleans it up.
if herdr_runs; then
  herdr_xdg=$tmp_home/herdr-xdg
  mkdir -p "$herdr_xdg/herdr"
  ln -sf "$root/config/herdr/config.toml" "$herdr_xdg/herdr/config.toml"
  # herdr prints its diagnostics and falls back to defaults rather than dying,
  # so the exit status is the whole signal; the output is for the reader.
  if ! out=$(XDG_CONFIG_HOME=$herdr_xdg herdr config check 2>&1); then
    printf '%s\n' "$out" >&2
    fail "herdr config check rejects config/herdr/config.toml"
  fi
  ok "herdr config check"
else
  fail "herdr does not run here, and the shared Brewfile installs it on every Mac"
fi

# The six Plannotator keys, by command name. `config check` passes a file whose
# key blocks parsed and then resolved to nothing, so the names are asserted here
# and, on a machine that has bootstrapped, against the actions the installed
# plugin actually publishes. That second half is what turns an upstream rename
# red instead of silent. It reads plugins.json, the registry `herdr plugin
# install` writes, because `herdr plugin action list` needs a running server.
herdr_json=$(yq -p toml -o json config/herdr/config.toml) \
  || fail "config/herdr/config.toml does not parse"
CFG_JSON=$herdr_json PLUGINS=${XDG_CONFIG_HOME:-$HOME/.config}/herdr/plugins.json \
python3 - <<'HERDRKEYS' || fail "herdr keys"
import sys, os, json

want = {
    "annotate.capture",
    "annotate.copy-context",
    "annotate.copy-archive",
    "annotate.manage",
    "annotate.paste-archive",
    "annotate.send-archive",
}
cfg = json.loads(os.environ["CFG_JSON"])
errs = []

blocks = cfg.get("keys", {}).get("command", [])
got = {b.get("command") for b in blocks}
for missing in sorted(want - got):
    errs.append(f"config/herdr/config.toml binds no key to {missing}")
for extra in sorted(got - want):
    errs.append(f"config/herdr/config.toml binds {extra}, which is not one of the six")

# Every block is a plugin action on a prefix key. A block that lost its type
# would parse and then do something else entirely on the same keystroke.
for b in blocks:
    if b.get("type") != "plugin_action":
        errs.append(f"{b.get('command')} is type {b.get('type')!r}, expected 'plugin_action'")
    if not str(b.get("key", "")).startswith("prefix+"):
        errs.append(f"{b.get('command')} is bound to {b.get('key')!r}, which leaves the prefix")

path = os.environ["PLUGINS"]
if os.path.exists(path):
    with open(path) as fh:
        published = {
            f"{p['plugin_id']}.{a['id']}"
            for p in json.load(fh)
            for a in p.get("actions", [])
        }
    for gone in sorted(want - published):
        errs.append(f"{gone} is bound here but the installed plugin publishes no such action")
else:
    print(f"skip herdr keys against the installed plugin: {path} is missing")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
HERDRKEYS
ok "herdr keys"

# Karabiner's file is read as parsed JSON, since Karabiner may rewrite it with
# its own key order and indentation. Nothing here can press a key, so only
# typing on the board by hand proves that it types its keycaps.
#
# The § key is grave_accent_and_tilde only after the built-in swap runs, and
# Karabiner runs that swap before complex rules. Without the swap entry the
# same rules land on <>, so this probe checks the two together. right_option
# is Ghostty's Alt, and a rule emitting it turns a backtick into an Alt
# sequence, so the raw text may not name it at all, descriptions included.
[ -f config/karabiner/karabiner.json ] || fail "karabiner config: config/karabiner/karabiner.json is missing"
ROOT_JSON=$root_json python3 - <<'KARABINER' || fail "karabiner config"
import sys, os, json

src = "config/karabiner/karabiner.json"
errs = []
with open(src) as fh:
    text = fh.read()
cfg = json.loads(text)

row = json.loads(os.environ["ROOT_JSON"]).get("dotfiles", {}).get("~/.config/karabiner")
if row != "config/karabiner":
    errs.append(f"mise.toml maps ~/.config/karabiner to {row!r}, expected the directory config/karabiner")

if cfg.get("global", {}).get("show_in_menu_bar") is not False:
    errs.append(f"{src}: global.show_in_menu_bar is not false")
if "right_option" in text:
    errs.append(f"{src}: names right_option, which is Ghostty's Alt")

profiles = cfg.get("profiles", [])
if len(profiles) != 1:
    errs.append(f"{src}: {len(profiles)} profiles, expected 1")
profile = profiles[0] if profiles else {}
if profile.get("selected") is not True:
    errs.append(f"{src}: the profile is not selected")
if profile.get("virtual_hid_keyboard", {}).get("keyboard_type_v2") != "iso":
    errs.append(f"{src}: keyboard_type_v2 is not iso")

# One entry, the built-in board. An external board gets its own entry the day
# the user buys one.
devices = profile.get("devices", [])
if len(devices) != 1 or devices[0].get("identifiers") != {"is_keyboard": True} \
        or devices[0].get("swap_grave_accent_and_non_us_backslash") is not True:
    errs.append(f"{src}: devices is {devices!r}, expected only the built-in swap entry")

mods = profile.get("complex_modifications", {})
params = mods.get("parameters", {})
for key in ("basic.to_if_alone_timeout_milliseconds", "basic.to_if_held_down_threshold_milliseconds"):
    if params.get(key) != 200:
        errs.append(f"{src}: {key} is {params.get(key)!r}, expected 200")

rules = mods.get("rules", [])
if len(rules) != 3:
    errs.append(f"{src}: {len(rules)} rules, expected Caps Lock, Shift+§ and §")
else:
    def sole_manipulator(rule):
        found = rule.get("manipulators", [])
        if len(found) != 1:
            errs.append(f"{src}: rule {rule.get('description')!r} has {len(found)} manipulators, expected 1")
            return {}
        return found[0]
    caps, shifted, bare = (sole_manipulator(r) for r in rules)
    # optional any keeps Shift+Caps and Command+Caps working.
    if caps.get("from") != {"key_code": "caps_lock", "modifiers": {"optional": ["any"]}} \
            or caps.get("to") != [{"key_code": "left_control"}] \
            or caps.get("to_if_alone") != [{"key_code": "escape"}]:
        errs.append(f"{src}: the first rule is not Caps Lock to left_control, Escape alone")
    # Karabiner takes the first match, so Shift+§ has to come before bare §.
    for m, name in ((shifted, "second"), (bare, "third")):
        if m.get("from", {}).get("key_code") != "grave_accent_and_tilde":
            errs.append(f"{src}: the {name} rule is not on § (grave_accent_and_tilde)")
    if shifted.get("from", {}).get("modifiers") != {"mandatory": ["shift"]}:
        errs.append(f"{src}: the second rule does not require Shift")
    if "modifiers" in bare.get("from", {}):
        errs.append(f"{src}: the third rule takes modifiers, so it shadows Option+§ or Command+§")
    # Option+¨ is the dead tilde that Space commits, and Shift+Option+´ is a
    # direct backtick on Finnish.
    if shifted.get("to") != [{"key_code": "close_bracket", "modifiers": ["left_option"]},
                             {"key_code": "spacebar"}]:
        errs.append(f"{src}: Shift+§ does not emit left Option+¨ then Space")
    if bare.get("to") != [{"key_code": "equal_sign", "modifiers": ["left_shift", "left_option"]}]:
        errs.append(f"{src}: § does not emit left Shift+Option+´")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
KARABINER
ok "karabiner config"

# AeroSpace's file, parsed and read as structure. The real parser needs the
# server running, so a person checks by hand that AeroSpace accepts the file.
# A config file replaces every default bind, so the bind sets are exact. A bind
# this file leaves out does nothing.
#
# Borders reads its colours from the bar's palette, so this probe checks that
# file too. It sources the palette with an empty environment, so the caller's
# own variables cannot fill a name the file forgot.
#
# A missing aerospace.toml never reaches here: the manifest section above fails
# on its row. Its row for the palette names the directory, so the file itself
# needs the guard.
[ -f config/sketchybar/colors.sh ] || fail "aerospace config: config/sketchybar/colors.sh is missing"
sh -n config/sketchybar/colors.sh || fail "syntax config/sketchybar/colors.sh"
aerospace_json=$(yq -p toml -o json config/aerospace/aerospace.toml) \
  || fail "config/aerospace/aerospace.toml does not parse"
ROOT_JSON=$root_json AEROSPACE_JSON=$aerospace_json python3 - <<'AEROSPACE' || fail "aerospace config"
import sys, os, re, json, subprocess

src = "config/aerospace/aerospace.toml"
palette = "config/sketchybar/colors.sh"
errs = []
cfg = json.loads(os.environ["AEROSPACE_JSON"])
with open(src) as fh:
    text = fh.read()

rows = json.loads(os.environ["ROOT_JSON"]).get("dotfiles", {})
for target, want in (("~/.config/aerospace/aerospace.toml", src),
                     ("~/.config/sketchybar", "config/sketchybar")):
    if rows.get(target) != want:
        errs.append(f"mise.toml maps {target} to {rows.get(target)!r}, expected {want}")

if cfg.get("config-version") != 2:
    errs.append(f"{src}: config-version is {cfg.get('config-version')!r}, expected 2")
for key in ("start-at-login", "auto-reload-config"):
    if cfg.get(key) is not True:
        errs.append(f"{src}: {key} is not true")
# Under config-version 2 only a listed workspace survives being empty, and the
# bar draws all four.
if cfg.get("persistent-workspaces") != ["1", "2", "3", "4"]:
    errs.append(f"{src}: persistent-workspaces is {cfg.get('persistent-workspaces')!r}, expected 1 to 4")

# The file is diff-only. These keys would only restate AeroSpace's fallback,
# and there is no [exec] table because its default PATH already finds borders.
for key in ("default-root-container-layout", "default-root-container-orientation",
            "key-mapping", "accordion-padding", "exec",
            "enable-normalization-flatten-containers",
            "enable-normalization-opposite-orientation-for-nested-containers"):
    if key in cfg:
        errs.append(f"{src}: sets {key}, which the file leaves to AeroSpace's fallback")
modes = cfg.get("mode", {})
# A round Borders stroke shows only its outer half, so each gap is exactly
# that half per window and the borders fill the space with nothing between.
# macOS keeps windows out of a notched display's top strip even with the menu
# bar hidden, so only a display without a notch adds the 38-point bar.
startup = cfg.get("after-startup-command", [])
width = re.search(r" width=(\d+) ", startup[0] if startup else "")
half = int(width.group(1)) // 2 if width else None
want_gaps = {"inner": {"horizontal": 2 * half, "vertical": 2 * half} if half else None,
             "outer": {"left": half, "right": half, "bottom": half,
                       "top": [{"monitor": {"built-in": half}}, 38 + half]} if half else None}
if cfg.get("gaps") != want_gaps:
    errs.append(f"{src}: gaps are {cfg.get('gaps')!r}, expected {want_gaps!r} for Borders' width")
if set(modes) != {"main", "service"}:
    errs.append(f"{src}: modes are {sorted(modes)}, expected main and service")

main = modes.get("main", {}).get("binding", {})
want_main = {
    "alt-h": "focus left", "alt-j": "focus down", "alt-k": "focus up", "alt-l": "focus right",
    "alt-shift-h": "move left", "alt-shift-j": "move down",
    "alt-shift-k": "move up", "alt-shift-l": "move right",
    "alt-minus": "resize smart -50", "alt-equal": "resize smart +50",
    "alt-q": "workspace 1", "alt-w": "workspace 2", "alt-e": "workspace 3",
    "alt-r": "workspace 4",
    "alt-shift-q": "move-node-to-workspace --focus-follows-window 1",
    "alt-shift-w": "move-node-to-workspace --focus-follows-window 2",
    "alt-shift-e": "move-node-to-workspace --focus-follows-window 3",
    "alt-shift-r": "move-node-to-workspace --focus-follows-window 4",
    "alt-tab": "workspace-back-and-forth",
    "alt-shift-f": "fullscreen",
    "alt-shift-semicolon": "mode service",
}
if main != want_main:
    for key in sorted(set(main) | set(want_main)):
        if main.get(key) != want_main.get(key):
            errs.append(f"{src}: main bind {key} is {main.get(key)!r}, expected {want_main.get(key)!r}")
# Option with a digit types @ and $ on Finnish, Alt+F is zsh's forward-word,
# and Karabiner's § rules emit the last two chords, which AeroSpace would
# catch before the app does.
for key in main:
    if re.fullmatch(r"alt-(shift-)?\d", key) \
            or key in ("alt-f", "alt-shift-equal", "alt-rightSquareBracket"):
        errs.append(f"{src}: main mode binds {key}, which Finnish or Karabiner needs")

service = modes.get("service", {}).get("binding", {})
want_service = {
    "esc": ["reload-config", "mode main"],
    "r": ["flatten-workspace-tree", "mode main"],
    "f": ["layout floating tiling", "mode main"],
    "backspace": ["close-all-windows-but-current", "mode main"],
    "alt-shift-h": ["join-with left", "mode main"],
    "alt-shift-j": ["join-with down", "mode main"],
    "alt-shift-k": ["join-with up", "mode main"],
    "alt-shift-l": ["join-with right", "mode main"],
    "q": "enable off",
    "b": ["exec-and-forget sketchybar --bar hidden=toggle", "mode main"],
}
if service != want_service:
    for key in sorted(set(service) | set(want_service)):
        if service.get(key) != want_service.get(key):
            errs.append(f"{src}: service bind {key} is {service.get(key)!r}, expected {want_service.get(key)!r}")
if service.get("q") != "enable off":
    errs.append(f"{src}: service q is {service.get('q')!r}, expected 'enable off'")
# A mode command after enable registers hotkeys whose handler dies while the
# server is off.
for key, cmd in service.items():
    joined = " ".join(cmd) if isinstance(cmd, list) else str(cmd)
    if "enable" in joined and "mode" in joined:
        errs.append(f"{src}: service bind {key} runs both enable and mode")
# The bar subscribes to mode-changed, so this file only starts the bar and
# toggles it. The colors.sh path, the startup entry and service mode's b are
# the places the name may appear.
bar_start = ("exec-and-forget pkill -x sketchybar; for _ in {1..20}; do "
             "pgrep -qx sketchybar || break; sleep 0.1; done; sketchybar")
bar_toggle = "exec-and-forget sketchybar --bar hidden=toggle"
if "sketchybar" in text.replace("~/.config/sketchybar/colors.sh", "").replace(bar_start, "") \
        .replace(bar_toggle, ""):
    errs.append(f"{src}: names sketchybar outside the colors.sh path, the startup entry "
                "and the bar toggle")

# First match wins, so the float rule has to be last, and 0.21.3 refuses a
# callback with no if.
callbacks = cfg.get("on-window-detected", [])
if len(callbacks) != 4:
    errs.append(f"{src}: {len(callbacks)} window callbacks, expected 4")
for i, cb in enumerate(callbacks):
    if "if" not in cb:
        errs.append(f"{src}: window callback {i + 1} has no if")
if callbacks and (callbacks[-1].get("if") != "true" or callbacks[-1].get("run") != "layout floating"):
    errs.append(f"{src}: the last window callback is not if = 'true', run = 'layout floating'")
# The whole if string, so a changed joiner or a trailing && false cannot pass.
want_routes = [(["org.mozilla.thunderbird", "com.tinyspeck.slackmacgap"], "1"),
               (["net.librewolf.librewolf", "com.google.Chrome"], "2"),
               (["com.mitchellh.ghostty"], "3")]
for i, (ids, ws) in enumerate(want_routes):
    cb = callbacks[i] if i < len(callbacks) else {}
    want_if = " || ".join(f"test %{{app-bundle-id}} = {app}" for app in ids)
    if cb.get("if") != want_if or cb.get("run") != f"move-node-to-workspace {ws}":
        errs.append(f"{src}: window callback {i + 1} does not send {ids} to workspace {ws}")
for gone in ("app.zen-browser.zen", "net.imput.helium"):
    if gone in json.dumps(callbacks):
        errs.append(f"{src}: a window callback names {gone}, which this setup dropped")

startup = cfg.get("after-startup-command", [])
if len(startup) != 2:
    errs.append(f"{src}: after-startup-command has {len(startup)} entries, expected 2")
else:
    # The bar's entry must match Borders' kill and wait exactly, so a dropped wait fails.
    if startup[1] != bar_start:
        errs.append(f"{src}: after-startup-command's second entry is {startup[1]!r}, "
                    f"expected {bar_start!r}")
    # The whole kill and wait, so a dropped bound or a lone pgrep cannot pass.
    stop = ("pkill -x borders; for _ in {1..20}; do pgrep -qx borders || break; "
            "sleep 0.1; done; ")
    m = re.fullmatch(r"exec-and-forget (.*?)source ~/\.config/sketchybar/colors\.sh && (.*)",
                     startup[0])
    if m and m.group(1) != stop:
        errs.append(f"{src}: after-startup-command does not stop an earlier borders "
                    "and wait for it to exit")
    args = m.group(2).split() if m else []
    if not args or args[0] != "borders" \
            or "active_color=$ACCENT" not in args or "inactive_color=$GUTTER" not in args:
        errs.append(f"{src}: after-startup-command does not source the palette and start borders "
                    "with $ACCENT and $GUTTER")

# The names a bare shell exports, such as PWD and SHLVL, are subtracted so
# only the palette's own exports remain.
def exported(script):
    out = subprocess.run(["env", "-i", "/bin/sh", "-c", script, "sh", palette],
                         capture_output=True, text=True)
    if out.returncode != 0:
        errs.append(f"{palette}: sourcing it failed: {out.stderr.strip()}")
    return dict(line.split("=", 1) for line in out.stdout.splitlines() if "=" in line)
colors = exported('. "./$1" && env')
for name in exported("env"):
    colors.pop(name, None)
want_names = {"FG", "FG_DIM", "GREY", "GUTTER", "ACCENT", "BAR_COLOR", "ITEM_BG", "PILL_BG",
              "HAIRLINE", "POPUP_BG", "RED", "GREEN", "YELLOW", "ORANGE", "MAGENTA"}
if set(colors) != want_names:
    errs.append(f"{palette}: exports {sorted(colors)}, expected {sorted(want_names)}")
for name, value in sorted(colors.items()):
    if not re.fullmatch(r"0x[0-9a-f]{8}", value):
        errs.append(f"{palette}: {name} is {value!r}, not 0xAARRGGBB")
for name, want in (("ACCENT", "0xff7aa2f7"), ("GUTTER", "0xff3b4261")):
    if colors.get(name) != want:
        errs.append(f"{palette}: {name} is {colors.get(name)!r}, expected {want}")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
AEROSPACE
ok "aerospace config"

# The bar. Each script runs as SketchyBar runs it, with NAME, SENDER and
# CONFIG_DIR and nothing else from this shell, against stubs on PATH. The
# sketchybar stub writes each call as one shell-quoted line, so a label that
# splits into two arguments shows in the log, and a glyph reads as its code
# point, such as <U+F4BC>. The other stubs log their arguments, print the
# case's fixture and exit with its code.
bar_dir=config/sketchybar
[ -x /opt/homebrew/bin/bash ] || fail "bar: /opt/homebrew/bin/bash is missing; the shared Brewfile installs it"
for f in $bar_dir/sketchybarrc $bar_dir/plugins/*; do
  [ "$(head -n 1 "$f")" = '#!/opt/homebrew/bin/bash' ] \
    || fail "bar: $f does not start with #!/opt/homebrew/bin/bash"
  [ -x "$f" ] || fail "bar: $f is not executable"
  /opt/homebrew/bin/bash -n "$f" || fail "syntax $f"
  # A theme change must touch colors.sh alone.
  if grep -Eq '0x[0-9a-fA-F]{8}' "$f"; then fail "bar: $f names a hex colour"; fi
done

bar=$tmp_home/bar
mkdir -p "$bar/stubs"
# The stubs run with an empty environment, where a mise shim finds no python.
printf '#!%s\n' "$(python3 -c 'import sys; print(sys.executable)')" >"$bar/stubs/sketchybar"
cat >>"$bar/stubs/sketchybar" <<'EOF'
import os, re, shlex, sys
args = ["sketchybar"] + [re.sub(r"[^\x00-\x7f]", lambda m: f"<U+{ord(m[0]):04X}>", a) for a in sys.argv[1:]]
with open(os.environ["BAR_LOG"], "a") as fh:
    fh.write(shlex.join(args) + "\n")
sys.exit(int(os.environ["BAR_SB_EXIT"]))
EOF
for name in networksetup pmset ipconfig memory_pressure ps sysctl pgrep date open; do
  cat >"$bar/stubs/$name" <<'EOF'
#!/bin/sh
name=${0##*/}
echo "$name $*" >>"$BAR_LOG"
if [ -f "$BAR_FIX/$name" ]; then cat "$BAR_FIX/$name"; fi
exit "$(cat "$BAR_FIX/$name.exit" 2>/dev/null || echo 0)"
EOF
done
# aerospace answers each query from its own fixture, so one case can set the
# windows, the focus and the event stream apart. A hold file keeps subscribe
# open after its events, the way a live AeroSpace does, and records its pid.
cat >"$bar/stubs/aerospace" <<'EOF'
#!/bin/sh
echo "aerospace $*" >>"$BAR_LOG"
case "$1 $2" in
  "subscribe "*) key=subscribe ;;
  "list-windows --all") key=windows ;;
  "list-workspaces --focused") key=focused-workspace ;;
  *) key=other ;;
esac
if [ -f "$BAR_FIX/aerospace.$key" ]; then cat "$BAR_FIX/aerospace.$key"; fi
if [ "$key" = subscribe ] && [ -f "$BAR_FIX/aerospace.subscribe.hold" ]; then
  echo $$ >"$BAR_FIX/aerospace.subscribe.pid"
  exec sleep 30
fi
exit "$(cat "$BAR_FIX/aerospace.$key.exit" 2>/dev/null || echo 0)"
EOF
chmod +x "$bar"/stubs/*

bar_reset() { rm -rf "$bar/fix" "$bar/tmp"; mkdir "$bar/fix" "$bar/tmp"; : >"$bar/log"; }
bar_fixture() { # $1: command, $2: what it prints, $3: its exit code
  printf '%s\n' "$2" >"$bar/fix/$1"
  echo "${3:-0}" >"$bar/fix/$1.exit"
}
bar_run() { # $1: case, $2: script under config/sketchybar, $3: NAME, then its arguments
  # BAR_SB_EXIT, when set, is the exit code of every sketchybar call, and
  # BAR_SENDER the event SketchyBar names.
  bar_case=$1 bar_script=$2 bar_name=$3 bar_sender=${BAR_SENDER:-routine} bar_sb_exit=${BAR_SB_EXIT:-0}
  shift 3
  # sh keeps an assignment made before a function call, so these would
  # otherwise reach every later case.
  unset BAR_SENDER BAR_SB_EXIT
  # HOMEBREW_PREFIX keeps review.sh off this Mac's real gh.
  env -i HOME="$bar" PATH="$bar/stubs:/usr/bin:/bin" HOMEBREW_PREFIX="$bar/homebrew" CONFIG_DIR="$root/$bar_dir" \
    TMPDIR="$bar/tmp/" NAME="$bar_name" SENDER="$bar_sender" BAR_LOG="$bar/log" BAR_FIX="$bar/fix" \
    BAR_SB_EXIT="$bar_sb_exit" \
    "$root/$bar_dir/$bar_script" "$@" 2>"$bar/err" || fail "bar: $bar_case exited nonzero"
  if [ -s "$bar/err" ]; then fail "bar: $bar_case wrote to stderr: $(cat "$bar/err")"; fi
}
bar_log_is() { # $1: the log the last bar_run must have written
  [ "$(cat "$bar/log")" = "$1" ] || fail "bar: $bar_case logged:
$(cat "$bar/log")"
}
bar_gone() { # $1: a pid; true once it has exited, within 3 s
  bar_i=0
  while [ $bar_i -lt 30 ]; do
    case $(ps -o stat= -p "$1") in '' | Z*) return 0 ;; esac
    sleep 0.1
    bar_i=$((bar_i + 1))
  done
  return 1
}
bar_color() { env -i /bin/sh -c '. "./$1" && eval "echo \$$2"' sh $bar_dir/colors.sh "$1"; }
bar_fg=$(bar_color FG) bar_red=$(bar_color RED) bar_grey=$(bar_color GREY)
bar_accent=$(bar_color ACCENT) bar_dark=$(bar_color BAR_COLOR) bar_pill=$(bar_color PILL_BG)
bar_orange=$(bar_color ORANGE)

# The Wi-Fi port is en7 here, so a hard-coded en0 fails.
bar_reset
bar_fixture networksetup 'Hardware Port: Ethernet Adapter (en3)
Device: en3
Ethernet Address: 4a:54:21:a3:2e:b9

Hardware Port: Wi-Fi
Device: en7
Ethernet Address: fc:b2:14:af:90:c5'
bar_run sketchybarrc sketchybarrc ""
# The rc starts the event loop in the background. With no events it ends at
# once, and the test reads the log only after it has.
bar_i=0
until grep -q '^aerospace subscribe' "$bar/log" || [ $bar_i -ge 30 ]; do sleep 0.1; bar_i=$((bar_i + 1)); done
if bar_loop=$(cat "$bar/tmp/sketchybar-aerospace-events.pid" 2>/dev/null); then
  bar_gone "$bar_loop" || fail "bar: the event loop sketchybarrc started never ended"
fi
if [ -s "$bar/err" ]; then fail "bar: sketchybarrc's event loop wrote to stderr: $(cat "$bar/err")"; fi
BAR_LOG=$bar/log CONFIG_DIR=$root/$bar_dir BAR_COLOR=$(bar_color BAR_COLOR) FG=$bar_fg \
python3 - <<'BAR' || fail "bar: sketchybarrc"
import os, shlex, sys
errs = []
plugins = os.environ["CONFIG_DIR"] + "/plugins"
lines = open(os.environ["BAR_LOG"]).read().splitlines()
others = [l for l in lines if not l.startswith("sketchybar ")]
subscribe = "aerospace subscribe focus-changed focused-workspace-changed mode-changed"
if others != ["networksetup -listallhardwareports", subscribe]:
    errs.append(f"ran {others}, expected networksetup -listallhardwareports and the event loop's {subscribe}")
# The loop's first --set fails on an item not yet added, and that ends it.
elif max(i for i, l in enumerate(lines) if " --add " in l) > lines.index(subscribe):
    errs.append("the event loop starts before every item is added")

def pairs(args):
    out = {}
    for a in args:
        if "=" not in a:
            errs.append(f"{a!r} is not property=value")
            continue
        k, v = a.split("=", 1)
        out[k] = v
    return out

bar, defaults, items, flags, custom = {}, {}, {}, [], []
for line in lines:
    if not line.startswith("sketchybar "):
        continue
    argv = shlex.split(line)[1:]
    i = 0
    while i < len(argv):
        flag, args, i = argv[i], [], i + 1
        while i < len(argv) and not argv[i].startswith("--"):
            args.append(argv[i])
            i += 1
        flags.append(flag)
        if flag == "--bar":
            bar.update(pairs(args))
        elif flag == "--default":
            defaults.update(pairs(args))
        elif flag == "--add" and len(args) in (2, 3) and args[0] == "event":
            custom.append(tuple(args[1:]))
        elif flag == "--add" and len(args) == 3 and args[0] == "item":
            items[args[1]] = {"position": args[2], "props": {}, "events": []}
        elif flag in ("--set", "--subscribe") and args and args[0] in items:
            if flag == "--set":
                items[args[0]]["props"].update(pairs(args[1:]))
                items[args[0]]["sets"] = items[args[0]].get("sets", []) + args[1:]
            else:
                items[args[0]]["events"] += args[1:]
                # SketchyBar refuses a subscription to a custom event it has not been told about.
                for e in args[1:]:
                    if (e.startswith("aerospace_") or e == "screen_unlocked") and e not in [c[0] for c in custom]:
                        errs.append(f"{args[0]} subscribes to {e} before sketchybarrc adds it")
        elif flag != "--update" or args:
            errs.append(f"unexpected {flag} {args}")
if not flags or flags[-1] != "--update":
    errs.append("the last call is not --update, so the readouts wait for their first poll")

# The bar covers the native menu bar, which macOS still slides in on a hover.
want_bar = {"height": "38", "position": "top", "y_offset": "0", "display": "all",
            "topmost": "on", "color": os.environ["BAR_COLOR"], "border_width": "0"}
if not os.environ["BAR_COLOR"].startswith("0xff"):
    errs.append(f"BAR_COLOR is {os.environ['BAR_COLOR']}, not opaque, so the native menu bar shows through")
if bar != want_bar:
    errs.append(f"bar is {bar}, expected {want_bar}")
want_defaults = {"icon.font": "Symbols Nerd Font:Regular:14.0", "icon.color": os.environ["FG"],
                 "label.font": "Monaspace Neon:Regular:13.0", "label.color": os.environ["FG"]}
for k, v in want_defaults.items():
    if defaults.get(k) != v:
        errs.append(f"default {k} is {defaults.get(k)!r}, expected {v!r}")

wifi_click = "open 'x-apple.systempreferences:com.apple.wifi-settings-extension'"
app_font = "sketchybar-app-font:Regular:14.0"
# Only workspace.1 polls, and its run redraws all four.
want = [("workspace.1", "left", {"update_freq": "10", "script": f"{plugins}/workspaces.sh",
                                 "click_script": "aerospace workspace 1", "label.font": app_font},
         ["screen_unlocked"])]
want += [(f"workspace.{n}", "left", {"click_script": f"aerospace workspace {n}", "label.font": app_font}, [])
         for n in range(2, 5)]
# The badge stays hidden until the loop's first mode event.
want += [
    ("mode", "left", {"drawing": "off"}, []),
    ("clock", "right", {"update_freq": "30", "script": f"{plugins}/clock.sh"}, ["screen_unlocked"]),
    ("wifi", "right", {"update_freq": "60", "script": f"{plugins}/wifi.sh en7",
                       "click_script": wifi_click}, ["wifi_change", "system_woke", "screen_unlocked"]),
    ("battery", "right", {"update_freq": "120", "script": f"{plugins}/battery.sh"},
     ["power_source_change", "system_woke", "screen_unlocked"]),
    ("memory", "right", {"update_freq": "15", "script": f"{plugins}/memory.sh"}, ["screen_unlocked"]),
    ("cpu", "right", {"update_freq": "5", "script": f"{plugins}/cpu.sh"}, ["screen_unlocked"]),
    ("watchdog", "right", {"update_freq": "10", "script": f"{plugins}/watchdog.sh",
                           "drawing": "off"}, []),
]
# Added last, so they sit nearest the notch. The chips stay hidden until their
# first fetch, and each popup's ten rows until a fetch fills them. SketchyBar
# has no event for a click elsewhere, so a popup closes when the pointer
# leaves it, or when the event loop says another window took focus.
# SketchyBar restarts an item's poll count on every run of its script, so a
# chip that took those events would never poll while focus kept changing. A
# hidden item takes them instead.
for forge in ("gitlab", "github"):
    chip = f"review.{forge}"
    want.append((chip, "right", {"update_freq": "120", "script": f"{plugins}/review.sh {forge}",
                                 "click_script": "sketchybar --set $NAME popup.drawing=toggle",
                                 "drawing": "off"},
                 ["system_woke", "screen_unlocked"]))
    want += [(f"{chip}.row.{n}", f"popup.{chip}", {"drawing": "off", "script": f"{plugins}/hover.sh"},
              ["mouse.entered", "mouse.exited"]) for n in range(1, 11)]
want.append(("review.close", "right", {"script": f"{plugins}/review.sh close", "drawing": "off"},
             ["mouse.exited.global", "aerospace_focus_change"]))
# The event loop triggers the focus change, and review.close closes the popups
# on it. macOS posts the unlock, which the readouts redraw on.
want_custom = [("aerospace_focus_change",), ("screen_unlocked", "com.apple.screenIsUnlocked")]
if custom != want_custom:
    errs.append(f"custom events are {custom}, expected {want_custom}")
if list(items) != [w[0] for w in want]:
    errs.append(f"items are {list(items)}, expected {[w[0] for w in want]}")
wiring = ("update_freq", "script", "click_script", "drawing", "label.font")
for name, position, props, events in want:
    item = items.get(name)
    if item is None:
        continue
    got = {k: v for k, v in item["props"].items() if k in wiring}
    if item["position"] != position:
        errs.append(f"{name} is at {item['position']}, expected {position}")
    if got != props:
        errs.append(f"{name} is wired {got}, expected {props}")
    if item["events"] != events:
        errs.append(f"{name} subscribes to {item['events']}, expected {events}")
    # Setting a background colour turns the background on, so a row's
    # drawing=off must come after its colour or every row starts lit.
    if ".row." in name:
        sets = [a.split("=", 1)[0] for a in item.get("sets", [])]
        if "background.drawing" not in sets or "background.color" not in sets \
                or max(i for i, k in enumerate(sets) if k == "background.drawing") \
                < max(i for i, k in enumerate(sets) if k == "background.color"):
            errs.append(f"{name} sets its background colour after background.drawing=off, so it starts lit")
    script = item["props"].get("script", "").split(" ")[0]
    if script and not os.access(script, os.X_OK):
        errs.append(f"{name}'s script {script} is not an executable file")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
BAR

bar_reset
bar_fixture date '27/10/2026 16:17'
bar_run "clock" plugins/clock.sh clock
bar_log_is "date +%d/%m/%Y %H:%M
sketchybar --set clock drawing=on 'label=27/10/2026 16:17'"
bar_reset
bar_fixture date '' 1
bar_run "clock, date failing" plugins/clock.sh clock
bar_log_is "date +%d/%m/%Y %H:%M
sketchybar --set clock drawing=off"

# 32.2 over four cores rounds down to 8.
bar_reset
bar_fixture ps '  1.8
 10.0
 20.4'
bar_fixture sysctl 4
bar_run "cpu" plugins/cpu.sh cpu
bar_log_is "ps -A -o %cpu=
sysctl -n hw.ncpu
sketchybar --set cpu drawing=on 'icon=<U+F4BC>' label=8%"
bar_reset
bar_fixture ps '  1.8'
bar_fixture sysctl '' 1
bar_run "cpu, sysctl failing" plugins/cpu.sh cpu
bar_log_is "ps -A -o %cpu=
sysctl -n hw.ncpu
sketchybar --set cpu drawing=off"

bar_reset
bar_fixture memory_pressure 'The system has 17179869184 (1048576 pages with a page size of 16384).
Pageouts: 2585

System-wide memory free percentage: 77%'
bar_run "memory" plugins/memory.sh memory
bar_log_is "memory_pressure 
sketchybar --set memory drawing=on 'icon=<U+F035B>' label=23%"
bar_reset
bar_fixture memory_pressure '' 1
bar_run "memory, memory_pressure failing" plugins/memory.sh memory
bar_log_is "memory_pressure 
sketchybar --set memory drawing=off"

# pmset's battery line, with its tab, as this Mac prints it.
bar_batt() { # $1: power source, $2: percentage, $3: state
  printf "Now drawing from '%s'\n -InternalBattery-0 (id=27459683)\t%s%%; %s; 6:16 remaining present: true" \
    "$1" "$2" "$3"
}
bar_reset
bar_fixture pmset "$(bar_batt 'Battery Power' 73 discharging)"
bar_run "battery discharging" plugins/battery.sh battery
bar_log_is "pmset -g batt
sketchybar --set battery drawing=on 'icon=<U+F241>' icon.color=$bar_fg label=73% label.color=$bar_fg"
bar_reset
bar_fixture pmset "$(bar_batt 'AC Power' 45 charging)"
bar_run "battery charging" plugins/battery.sh battery
bar_log_is "pmset -g batt
sketchybar --set battery drawing=on 'icon=<U+F0084>' icon.color=$bar_fg label=45% label.color=$bar_fg"
bar_reset
bar_fixture pmset "$(bar_batt 'Battery Power' 20 discharging)"
bar_run "battery at 20%" plugins/battery.sh battery
bar_log_is "pmset -g batt
sketchybar --set battery drawing=on 'icon=<U+F243>' icon.color=$bar_red label=20% label.color=$bar_red"
bar_reset
bar_fixture pmset "Now drawing from 'AC Power'"
bar_run "no battery" plugins/battery.sh battery
bar_log_is "pmset -g batt
sketchybar --set battery drawing=off"

bar_reset
bar_fixture ipconfig '<dictionary> {
  InterfaceType : WiFi
  LinkStatusActive : TRUE
}'
bar_run "wifi active" plugins/wifi.sh wifi en7
bar_log_is "ipconfig getsummary en7
sketchybar --set wifi drawing=on 'icon=<U+F05A9>'"
bar_reset
bar_fixture ipconfig '<dictionary> {
  Active : FALSE
  LinkStatusActive : FALSE
}'
bar_run "wifi inactive" plugins/wifi.sh wifi en7
bar_log_is "ipconfig getsummary en7
sketchybar --set wifi drawing=on 'icon=<U+F05AA>'"
bar_reset
bar_fixture ipconfig '' 1
bar_run "wifi, ipconfig failing" plugins/wifi.sh wifi en7
bar_log_is "ipconfig getsummary en7
sketchybar --set wifi drawing=off"
bar_reset
bar_run "no wifi device" plugins/wifi.sh wifi
bar_log_is "sketchybar --set wifi drawing=off"

# AeroSpace starts the bar, so it is the watchdog's ancestor, and pgrep skips
# ancestors without -a. Without it the bar quits the moment AeroSpace starts it.
bar_reset
bar_run "watchdog, AeroSpace running" plugins/watchdog.sh watchdog
bar_log_is "pgrep -aqx AeroSpace"
bar_reset
bar_fixture pgrep '' 1
bar_run "watchdog, AeroSpace gone" plugins/watchdog.sh watchdog
bar_log_is "pgrep -aqx AeroSpace
sketchybar --exit"

# Windows on 1, 3 and 4 with 3 focused. Slack has two windows on 1 and shows
# once, and an app the map lacks falls back to :default:.
bar_windows='1|Slack
3|Ghostty
1|Google Chrome
4|Nonexistent App
1|Slack'
# Each pill gets one --set for these windows.
bar_pills="--set workspace.1 background.color=$bar_pill icon.color=$bar_fg label.color=$bar_fg 'label=:slack: :google_chrome:' label.drawing=on"
bar_pills="$bar_pills --set workspace.2 background.color=$bar_pill icon.color=$bar_grey label.drawing=off"
bar_pills="$bar_pills --set workspace.3 background.color=$bar_accent icon.color=$bar_dark label.color=$bar_dark label=:ghostty: label.drawing=on"
bar_pills="$bar_pills --set workspace.4 background.color=$bar_pill icon.color=$bar_fg label.color=$bar_fg label=:default: label.drawing=on"
bar_reset
bar_fixture aerospace.windows "$bar_windows"
bar_fixture aerospace.focused-workspace 3
bar_run "workspaces" plugins/workspaces.sh workspace.1
bar_log_is "aerospace list-windows --all --format %{workspace}|%{app-name}
aerospace list-workspaces --focused
sketchybar $bar_pills"
# AeroSpace not answering leaves the pills as they were.
bar_reset
bar_fixture aerospace.windows '' 1
bar_run "workspaces, aerospace failing" plugins/workspaces.sh workspace.1
bar_log_is "aerospace list-windows --all --format %{workspace}|%{app-name}"

# gh and glab are Homebrew tools, so their stubs sit only in the temp
# HOMEBREW_PREFIX's bin, and bar_run leaves that off PATH. Each answers from a
# fixture per subcommand, such as gh.api, and glab records the variables it
# saw.
bar_brew_bin=$bar/homebrew/bin
mkdir -p "$bar_brew_bin"
cat >"$bar_brew_bin/gh" <<'EOF'
#!/bin/sh
echo "gh $*" >>"$BAR_LOG"
key=gh.$1
if [ -f "$BAR_FIX/$key" ]; then cat "$BAR_FIX/$key"; fi
exit "$(cat "$BAR_FIX/$key.exit" 2>/dev/null || echo 0)"
EOF
cat >"$bar_brew_bin/glab" <<'EOF'
#!/bin/sh
echo "glab $*" >>"$BAR_LOG"
echo "$GLAB_CONFIG_DIR $GLAB_SEND_TELEMETRY $GITLAB_HOST $GLAB_CHECK_UPDATE" >>"$BAR_FIX/glab.env"
key=glab.$1
if [ -f "$BAR_FIX/$key" ]; then cat "$BAR_FIX/$key"; fi
exit "$(cat "$BAR_FIX/$key.exit" 2>/dev/null || echo 0)"
EOF
chmod +x "$bar_brew_bin"/*
# The stub sketchybar's log line for these arguments.
bar_line() { python3 -c 'import shlex, sys; print(shlex.join(sys.argv[1:]))' sketchybar "$@"; }


bar_gh_query='gh api -X GET search/issues -f q=is:pr is:open draft:false archived:false review-requested:@me -f per_page=10'
bar_gh_items() { # $1: how many rows, numbered from 1
  python3 - "$1" <<'EOF'
import json, sys
print(",".join(json.dumps({"repository_url": "https://api.github.com/repos/acme/web", "number": n,
                           "title": f"Fix bug {n}", "html_url": f"https://github.com/acme/web/pull/{n}"})
               for n in range(1, int(sys.argv[1]) + 1)))
EOF
}
# The stub's log line for a chip showing $3 with $4 rows. Row n reads
# "$5n  Fix bug n" and opens "$6n". Every row is $7 wide, the longest row's
# width, so its highlight and click span the popup.
bar_review_line() { # $1: forge, $2: icon, $3: count, $4: rows shown, $5: label prefix, $6: URL prefix, $7: row width
  python3 - "$@" <<'EOF'
import shlex, sys
forge, icon, count, shown, label, url, width = sys.argv[1:]
chip = f"review.{forge}"
args = ["sketchybar", "--set", chip, "drawing=on", f"icon={icon}", f"label={count}"]
for n in range(1, 11):
    if n <= int(shown):
        args += ["--set", f"{chip}.row.{n}", "drawing=on", f"label={label}{n}  Fix bug {n}",
                 f"width={width}", f"click_script=open '{url}{n}'; sketchybar --set {chip} popup.drawing=off "
                 f"--set {chip}.row.{n} background.drawing=off"]
    else:
        args += ["--set", f"{chip}.row.{n}", "drawing=off"]
print(shlex.join(args))
EOF
}
# Monaspace Neon at 13 points, measured in a live popup, draws a row 16 + 8.05
# points a character wide. Ten rows' longest label is "acme/web#10  Fix bug
# 10", 23 characters, so 202. Three rows' is 21 characters, so 186.
# The search returns at most ten rows but the whole count.
bar_reset
bar_fixture gh.api "{\"total_count\": 14, \"items\": [$(bar_gh_items 10)]}"
bar_run "github chip, 14 requests" plugins/review.sh review.github github
bar_log_is "$bar_gh_query
$(bar_review_line github '<U+F09B>' 14 10 acme/web# https://github.com/acme/web/pull/ 202)"
bar_reset
bar_fixture gh.api "{\"total_count\": 3, \"items\": [$(bar_gh_items 3)]}"
bar_run "github chip, 3 requests" plugins/review.sh review.github github
bar_log_is "$bar_gh_query
$(bar_review_line github '<U+F09B>' 3 3 acme/web# https://github.com/acme/web/pull/ 186)"
bar_reset
bar_fixture gh.api '{"total_count": 0, "items": []}'
bar_run "github chip, none" plugins/review.sh review.github github
bar_log_is "$bar_gh_query
$(bar_line --set review.github drawing=off popup.drawing=off)"
# Without a login gh exits 4 before any request, measured with gh 2.103.0.
bar_reset
bar_fixture gh.api '' 4
bar_run "github chip, no login" plugins/review.sh review.github github
bar_log_is "$bar_gh_query
$(bar_line --set review.github drawing=off popup.drawing=off)"
bar_reset
bar_fixture gh.api '{"message": "Bad credentials"}' 1
bar_run "github chip, api failing" plugins/review.sh review.github github
bar_log_is "$bar_gh_query
$(bar_line --set review.github drawing=off popup.drawing=off)"

# Forge text comes from strangers. A hostile title must reach the label as
# text. sh runs the row's click as SketchyBar does, and the click must open
# the hostile URL as one argument and run nothing else.
bar_hostile_is() { # $1: the chip, $2: row 1's label, $3: the URL its click opens
  bar_click=$(BAR_LOG=$bar/log CHIP=$1 WANT=$2 python3 - <<'EOF'
import os, shlex, sys
chip, want = os.environ["CHIP"], "label=" + os.environ["WANT"]
argv = shlex.split(open(os.environ["BAR_LOG"]).read().splitlines()[-1])
row = argv[argv.index(f"{chip}.row.1") + 1:argv.index(f"{chip}.row.2") - 1]
if row[:2] != ["drawing=on", want]:
    sys.exit(f"  row 1 is {row}, expected {want!r}")
print(next(a for a in row if a.startswith("click_script=")).removeprefix("click_script="))
EOF
  ) || fail "bar: $bar_case: $(cat "$bar/log")"
  : >"$bar/log"
  (cd "$bar/tmp" && env -i PATH="$bar/stubs:/usr/bin:/bin" BAR_LOG="$bar/log" BAR_FIX="$bar/fix" BAR_SB_EXIT=0 \
    /bin/sh -c "$bar_click") || fail "bar: $bar_case: the row's click failed"
  [ ! -e "$bar/tmp/pwned" ] || fail "bar: $bar_case: the row's click ran the URL as shell"
  bar_case="$bar_case, the row's click"
  bar_log_is "open $3
$(bar_line --set "$1" popup.drawing=off --set "$1.row.1" background.drawing=off)"
}
bar_hostile_title='it'"'"'s $(touch pwned); touch pwned\tnow'
bar_hostile_label="it's \$(touch pwned); touch pwned now"
bar_reset
bar_fixture gh.api '{"total_count": 1, "items": [{"repository_url": "https://api.github.com/repos/acme/web",
  "number": 7, "title": "'"$bar_hostile_title"'", "html_url": "https://github.com/acme/web/pull/7?q='"'"';touch pwned;'"'"'"}]}'
bar_run "github chip, hostile title" plugins/review.sh review.github github
bar_hostile_is review.github "acme/web#7  $bar_hostile_label" "https://github.com/acme/web/pull/7?q=';touch pwned;'"

# The pointer leaving the chips and their popups only closes both popups. A
# fetch here would cost a request on every pass of the mouse.
bar_reset
BAR_SENDER=mouse.exited.global bar_run "popups, pointer gone" plugins/review.sh review.close close
bar_log_is "$(bar_line --set review.gitlab popup.drawing=off --set review.github popup.drawing=off)"

# A popup row lights up under the pointer.
bar_reset
BAR_SENDER=mouse.entered bar_run "row hover" plugins/hover.sh review.gitlab.row.2
bar_log_is "$(bar_line --set review.gitlab.row.2 background.drawing=on)"
bar_reset
BAR_SENDER=mouse.exited bar_run "row hover gone" plugins/hover.sh review.gitlab.row.2
bar_log_is "$(bar_line --set review.gitlab.row.2 background.drawing=off)"

# A click in another window moves AeroSpace's focus, and the event loop
# passes that on. Both popups close without a fetch.
bar_reset
BAR_SENDER=aerospace_focus_change bar_run "popups, focus moved" plugins/review.sh review.close close
bar_log_is "$(bar_line --set review.gitlab popup.drawing=off --set review.github popup.drawing=off)"

# A personal Mac has no glab at all.
bar_reset
mv "$bar_brew_bin/glab" "$bar/glab.away"
bar_run "gitlab chip, no glab" plugins/review.sh review.gitlab gitlab
mv "$bar/glab.away" "$bar_brew_bin/glab"
bar_log_is "$(bar_line --set review.gitlab drawing=off popup.drawing=off)"
# glab config get reads only the config file, so it costs no request.
bar_reset
bar_run "gitlab chip, no login" plugins/review.sh review.gitlab gitlab
bar_log_is "glab config get user --host gitlab.com
$(bar_line --set review.gitlab drawing=off popup.drawing=off)"

# The GitLab rows' longest labels are 32 characters for ten, so 274, and 30
# for three, so 258.
bar_gl_query='glab api --hostname gitlab.com graphql -f query={ currentUser { reviewRequestedMergeRequests(state: opened, draft: false, reviewStates: [UNREVIEWED, REVIEW_STARTED, UNAPPROVED], first: 10, sort: UPDATED_DESC) { count nodes { iid title webUrl project { fullPath } } } } }'
bar_gl_json() { # $1: the count, $2: how many rows, numbered from 1
  python3 - "$1" "$2" <<'EOF'
import json, sys
nodes = [{"iid": str(n), "title": f"Fix bug {n}", "project": {"fullPath": "acme/platform/api"},
          "webUrl": f"https://gitlab.com/acme/platform/api/-/merge_requests/{n}"}
         for n in range(1, int(sys.argv[2]) + 1)]
print(json.dumps({"data": {"currentUser": {"reviewRequestedMergeRequests":
                                           {"count": int(sys.argv[1]), "nodes": nodes}}}}))
EOF
}
bar_reset
bar_fixture glab.config someone
bar_fixture glab.api "$(bar_gl_json 14 10)"
bar_run "gitlab chip, 14 requests" plugins/review.sh review.gitlab gitlab
bar_log_is "glab config get user --host gitlab.com
$bar_gl_query
$(bar_review_line gitlab '<U+F296>' 14 10 'acme/platform/api!' https://gitlab.com/acme/platform/api/-/merge_requests/ 274)"
# Unset, a glab that runs before any login writes a second config under
# Application Support, sends telemetry, checks for updates or follows a stray
# host.
[ "$(sort -u "$bar/fix/glab.env")" = "$bar/.config/glab-cli 0 gitlab.com false" ] \
  || fail "bar: gitlab chip: glab saw GLAB_CONFIG_DIR, GLAB_SEND_TELEMETRY, GITLAB_HOST and GLAB_CHECK_UPDATE as:
$(cat "$bar/fix/glab.env")"
bar_reset
bar_fixture glab.config someone
bar_fixture glab.api "$(bar_gl_json 3 3)"
bar_run "gitlab chip, 3 requests" plugins/review.sh review.gitlab gitlab
bar_log_is "glab config get user --host gitlab.com
$bar_gl_query
$(bar_review_line gitlab '<U+F296>' 3 3 'acme/platform/api!' https://gitlab.com/acme/platform/api/-/merge_requests/ 258)"
bar_reset
bar_fixture glab.config someone
bar_fixture glab.api "$(bar_gl_json 0 0)"
bar_run "gitlab chip, none" plugins/review.sh review.gitlab gitlab
bar_log_is "glab config get user --host gitlab.com
$bar_gl_query
$(bar_line --set review.gitlab drawing=off popup.drawing=off)"
# Every glab failure exits 1, and a revoked token answers with a null user.
bar_reset
bar_fixture glab.config someone
bar_fixture glab.api '{"message":"401 Unauthorized"}' 1
bar_run "gitlab chip, api failing" plugins/review.sh review.gitlab gitlab
bar_log_is "glab config get user --host gitlab.com
$bar_gl_query
$(bar_line --set review.gitlab drawing=off popup.drawing=off)"
bar_reset
bar_fixture glab.config someone
bar_fixture glab.api '{"data":{"currentUser":null}}'
bar_run "gitlab chip, null user" plugins/review.sh review.gitlab gitlab
bar_log_is "glab config get user --host gitlab.com
$bar_gl_query
$(bar_line --set review.gitlab drawing=off popup.drawing=off)"
bar_reset
bar_fixture glab.config someone
bar_fixture glab.api '{"data": {"currentUser": {"reviewRequestedMergeRequests": {"count": 1, "nodes": [{"iid": "7",
  "title": "'"$bar_hostile_title"'", "project": {"fullPath": "acme/platform/api"},
  "webUrl": "https://gitlab.com/acme/platform/api/-/merge_requests/7?q='"'"';touch pwned;'"'"'"}]}}}}'
bar_run "gitlab chip, hostile title" plugins/review.sh review.gitlab gitlab
bar_hostile_is review.gitlab "acme/platform/api!7  $bar_hostile_label" \
  "https://gitlab.com/acme/platform/api/-/merge_requests/7?q=';touch pwned;'"

bar_sb_log_is() { # $1: the sketchybar calls the last bar_run must have made
  [ "$(grep '^sketchybar ' "$bar/log")" = "$1" ] || fail "bar: $bar_case logged:
$(cat "$bar/log")"
}
# A paused AeroSpace sends mode-changed with no mode at all.
bar_reset
bar_fixture aerospace.subscribe '{"_event":"focus-changed","windowId":6772,"workspace":"3"}
{"_event":"mode-changed","mode":"service"}
{"_event":"mode-changed"}
{"_event":"mode-changed","mode":"main"}
{"_event":"focused-workspace-changed","prevWorkspace":"1","workspace":"3"}'
bar_fixture aerospace.windows "$bar_windows"
bar_fixture aerospace.focused-workspace 3
bar_run "event loop" plugins/aerospace_events.sh ""
grep -qx 'aerospace subscribe focus-changed focused-workspace-changed mode-changed' "$bar/log" \
  || fail "bar: the event loop does not subscribe to focus, workspace and mode: $(cat "$bar/log")"
bar_sb_log_is "sketchybar $bar_pills --trigger aerospace_focus_change
sketchybar --set mode drawing=on label=SERVICE background.color=$bar_orange
sketchybar --set mode drawing=on label=PAUSED background.color=$bar_red
sketchybar --set mode drawing=off
sketchybar $bar_pills --trigger aerospace_focus_change"
# The bar refusing a command means it has quit, so the loop must not outlive it.
bar_reset
bar_fixture aerospace.subscribe '{"_event":"mode-changed","mode":"main"}
{"_event":"mode-changed","mode":"service"}'
BAR_SB_EXIT=1 bar_run "event loop, bar gone" plugins/aerospace_events.sh ""
bar_sb_log_is "sketchybar --set mode drawing=off"

# A reload starts a second loop while the first still runs. The first must
# end and kill its subscribe, or every event draws twice.
bar_reset
: >"$bar/fix/aerospace.subscribe.hold"
env -i HOME="$bar" PATH="$bar/stubs:/usr/bin:/bin" CONFIG_DIR="$root/$bar_dir" TMPDIR="$bar/tmp/" \
  NAME="" SENDER=routine BAR_LOG="$bar/log" BAR_FIX="$bar/fix" BAR_SB_EXIT=0 \
  "$root/$bar_dir/plugins/aerospace_events.sh" 2>"$bar/err.first" &
bar_first=$!
bar_i=0
until [ -s "$bar/fix/aerospace.subscribe.pid" ] || [ $bar_i -ge 30 ]; do sleep 0.1; bar_i=$((bar_i + 1)); done
bar_first_sub=$(cat "$bar/fix/aerospace.subscribe.pid") || fail "bar: the first event loop never subscribed"
rm "$bar/fix/aerospace.subscribe.hold"
bar_run "event loop, a second copy" plugins/aerospace_events.sh ""
if ! bar_gone "$bar_first"; then kill "$bar_first"; fail "bar: a second event loop left the first running"; fi
wait "$bar_first" || true
bar_gone "$bar_first_sub" || fail "bar: the first event loop's subscribe outlived it"
if [ -s "$bar/err.first" ]; then fail "bar: the first event loop wrote to stderr: $(cat "$bar/err.first")"; fi
ok "bar"

# Ghostty's file, read by Ghostty. validate-config rejects an unknown key, a
# bad enum value, an unknown theme and an unknown action, but not an unknown
# font, so a person checks the font by hand. The cask links no binary onto
# PATH, and outside a Ghostty window the app's own directory is not on it.
ghostty_bin=$(command -v ghostty 2>/dev/null || true)
if [ -z "$ghostty_bin" ] && [ -x /Applications/Ghostty.app/Contents/MacOS/ghostty ]; then
  ghostty_bin=/Applications/Ghostty.app/Contents/MacOS/ghostty
fi
if [ -n "$ghostty_bin" ]; then
  if ! out=$("$ghostty_bin" +validate-config --config-file="$root/config/ghostty/config.ghostty" 2>&1); then
    printf '%s\n' "$out" >&2
    fail "ghostty +validate-config rejects config/ghostty/config.ghostty"
  fi
  # A file symlink, the way the row links it, so config-file resolves the way
  # it does on a real Mac. The temp HOME hides Application Support's
  # config.ghostty, which loads after the XDG file and would win.
  ghostty_xdg=$tmp_home/ghostty-xdg
  mkdir -p "$ghostty_xdg/ghostty"
  ln -sf "$root/config/ghostty/config.ghostty" "$ghostty_xdg/ghostty/config.ghostty"
  ghostty_resolved=$(HOME=$tmp_home XDG_CONFIG_HOME=$ghostty_xdg "$ghostty_bin" +show-config 2>&1) \
    || fail "ghostty +show-config"
  ghostty_default=$(HOME=$tmp_home "$ghostty_bin" +show-config --default 2>&1) \
    || fail "ghostty +show-config --default"
  ROOT_JSON=$root_json GHOSTTY_XDG=$ghostty_xdg GHOSTTY_RESOLVED=$ghostty_resolved \
    GHOSTTY_DEFAULT=$ghostty_default python3 - <<'GHOSTTY' || fail "ghostty config"
import sys, os, json

src = "config/ghostty/config.ghostty"
errs = []

def parse(lines):
    pairs = []
    for line in lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, _, value = line.partition("=")
        value = value.strip()
        if len(value) > 1 and value[0] == value[-1] == '"':
            value = value[1:-1]
        pairs.append((key.strip(), value))
    return pairs

# A keybind's value is trigger=action, and the trigger is what one line of
# the file replaces, so binds are keyed by trigger and everything else by key.
def table(pairs):
    scalars, binds = {}, {}
    for key, value in pairs:
        if key == "keybind":
            trigger, _, action = value.partition("=")
            binds[trigger] = action
        else:
            scalars[key] = value
    return scalars, binds

resolved, resolved_binds = table(parse(os.environ["GHOSTTY_RESOLVED"].splitlines()))
default, default_binds = table(parse(os.environ["GHOSTTY_DEFAULT"].splitlines()))
with open(src) as fh:
    tracked = parse(fh)

rows = json.loads(os.environ["ROOT_JSON"]).get("dotfiles", {})
if rows.get("~/.config/ghostty/config.ghostty") != src:
    errs.append(f"mise.toml maps ~/.config/ghostty/config.ghostty to {rows.get('~/.config/ghostty/config.ghostty')!r}, expected {src}")
# Ghostty still reads a plain config and loads config.ghostty after it, so a
# second row would split the settings across two files.
if "~/.config/ghostty/config" in rows:
    errs.append("mise.toml links ~/.config/ghostty/config beside config.ghostty")

want = {
    "font-family": "Monaspace Neon",
    "font-size": "12",
    "theme": "TokyoNight Night",
    "macos-option-as-alt": "right",
    "macos-titlebar-style": "hidden",
    "window-padding-x": "8",
    "window-padding-y": "8",
    "window-padding-balance": "true",
    "mouse-hide-while-typing": "true",
    "copy-on-select": "clipboard",
    "auto-update": "check",
    "config-file": "?" + os.environ["GHOSTTY_XDG"] + "/ghostty/config.local",
}
for key, value in want.items():
    if resolved.get(key) != value:
        errs.append(f"{src}: {key} resolves to {resolved.get(key)!r}, expected {value!r}")
# AeroSpace tiles a native tab as a window, so no key may open one.
if resolved_binds.get("super+t") != "new_window":
    errs.append(f"{src}: super+t is {resolved_binds.get('super+t')!r}, expected new_window")
for trigger, action in resolved_binds.items():
    if action == "new_tab":
        errs.append(f"{src}: {trigger} still opens a tab")

# Diff-only: a line that restates Ghostty's default is noise that hides the
# lines that matter.
for key, value in tracked:
    if key == "keybind":
        trigger, _, action = value.partition("=")
        if default_binds.get(trigger) == action:
            errs.append(f"{src}: keybind {trigger} restates the default {action}")
    elif default.get(key, "") == value:
        errs.append(f"{src}: {key} = {value} restates the default")

for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
GHOSTTY
  ok "ghostty config"
else
  printf 'skip ghostty config: no Ghostty binary on PATH or in /Applications\n'
fi

# The real parser, when a mise exists. It has no value as a pass/fail gate
# unless it can reach one.
#
# HOME is a temp directory, the way every other dry run above takes one. With
# the real HOME the dotfiles phase refuses to overwrite whatever already sits
# at a target and the run ends there, so the probe graded this laptop rather
# than the manifest and went redder with every row an area added. Against a
# fresh HOME the plan runs to the final hooks, which is the first time mise
# itself reaches the defaults, tools, task and hook phases here. The refusal
# is still worth knowing before a first bootstrap, so it is the warning below.
if command -v mise >/dev/null 2>&1; then
  # Inside $tmp_home so the trap above already cleans it up.
  mise_home=$tmp_home/mise-home
  mkdir -p "$mise_home"
  # HOME alone does not make it fresh. .zshenv exports XDG_CONFIG_HOME as an
  # absolute path, so both runs below would inherit the caller's and read the
  # real ~/.config/mise/config.toml through it. Measured: with it set,
  # `mise config ls` lists that file and all 30 of its tools. Unset for the
  # same reason the bat probe unsets it. Unsetting it is not enough on its own,
  # since mise still finds the same file by searching the clone's parents, so
  # both runs also take the ceiling set at the top of this file.
  #
  # MISE_TRUSTED_CONFIG_PATHS goes with it. This repo does not grant trust
  # through that variable, and inherited it would grant trust anyway: an
  # untrusted temp HOME exits 1 without it and 0 with it, which is exactly the
  # mutation the trust call below has to stay honest about.
  #
  # The same trust install.sh grants, pinned into the temp HOME for the reason
  # the zsh probe pins it: MISE_STATE_DIR outranks both HOME and an inherited
  # XDG_STATE_HOME. Untrusted, the dry run exits 1 on the manifest it never
  # read, so a missing grant cannot become a pass that asserted nothing.
  dry_state=$mise_home/.local/state/mise
  dry_trust=$(unset XDG_CONFIG_HOME MISE_TRUSTED_CONFIG_PATHS
              HOME=$mise_home MISE_STATE_DIR=$dry_state MISE_CEILING_PATHS=$mise_ceiling \
                mise trust "$root/mise.toml" 2>&1) \
    || fail "mise trust failed against the dry run's HOME: $dry_trust"
  # mise writes the plan to stderr, three hundred lines of it against this
  # manifest, so both streams are captured and printed only on a failure.
  plan=$(unset XDG_CONFIG_HOME MISE_TRUSTED_CONFIG_PATHS
         HOME=$mise_home MISE_STATE_DIR=$dry_state MISE_CEILING_PATHS=$mise_ceiling \
           mise bootstrap --dry-run 2>&1) || {
    printf '%s\n' "$plan" >&2
    fail "mise bootstrap --dry-run"
  }
  # The exit code alone does not say how far the run got, and the plan is now
  # hidden on success, so a mise that stopped early would look identical to one
  # that finished. This is the last phase header mise prints, and reaching it is
  # the whole reason the HOME above is a temp directory. A grep for package
  # names was the other candidate and lost: it echoed an assertion made
  # elsewhere, while this one is about truncation and nothing else asserts it.
  printf '%s\n' "$plan" | grep -q '^mise bootstrap: final hooks$' \
    || fail "mise bootstrap --dry-run stopped before the final hooks"
  ok "mise bootstrap --dry-run"
else
  printf 'skip mise bootstrap --dry-run: mise is not on PATH\n'
fi

# What the dotfiles phase above used to die on, read from the real HOME that
# the dry run deliberately cannot see. A warning and not a failure, for the
# same reason the ~/.gitconfig warning gives: a machine mid-migration is a
# legal state and the fresh Mac this repo targets holds none of these. Needs
# no mise, so it also tells a machine without one what a bootstrap would hit.
occupied=$(ROOT_JSON=$root_json python3 - <<'PY'
import os, json, pathlib

home = pathlib.Path.home()

def occupied(path):
    # What mise refuses, measured against `mise dot apply` 2026.9.8: a symlink
    # it overwrites, right or wrong or dangling, and anything else already
    # there it leaves alone and fails on. So a second bootstrap is silent here
    # and only a file placed by hand is named.
    if path.is_symlink():
        return False
    if path.exists():
        return True
    # A target under a parent that is a file does not exist and cannot be
    # created either. Rare, and the rule above would call it free.
    for parent in path.parents:
        if parent == home or parent == parent.parent:
            return False
        if parent.exists() and not parent.is_dir():
            return True
    return False

for target in json.loads(os.environ["ROOT_JSON"]).get("dotfiles", {}):
    # expanduser rather than slicing off "~/", so an absolute target is left
    # alone instead of being measured against the repo it is declared in.
    if occupied(pathlib.Path(target).expanduser()):
        print("  " + target)
PY
) || fail "dotfiles targets"
if [ -n "$occupied" ]; then
  printf 'warn a first bootstrap refuses these targets, which already hold files here; move them aside:\n%s\n' "$occupied"
fi
ok "dotfiles targets"

# Every tool in [tools], asserted present. `mise bootstrap --dry-run` above
# parses the manifest and installs nothing, so a backend that fails leaves no
# mark on this suite. Before this block, bat and delta were the only tools in
# the inventory named anywhere here, and both only as guards deciding whether
# to skip.
#
# The inventory is read from the tracked file rather than asked of mise. On a
# machine where ~/.config/mise/config.toml is not linked yet, mise reports no
# tools at all, so a probe that asked mise would print ok having asserted
# nothing. Reading the file cannot pass with zero coverage.
#
# `command -v` answers whether something on PATH has that name, not whether
# mise put it there. On a Mac carrying a brew bat or delta as well, a failed
# mise backend could still pass. A fresh Mac has no such overlap: brew installs
# eza, bash, the zsh plugins, btop, sketchybar and borders, and none of those
# is in [tools].
tools_in() {
  # One [tools] key per line. Strict: an unrecognised line is a failure, never
  # a skip, because a silently dropped tool is the failure this block exists to
  # catch. Verified against tomllib on both tracked files, keys and order.
  # A second argument lets the file have no [tools] table at all, which the
  # work overlay may; a table that yields nothing still fails.
  awk -v optional="${2:-}" '
    /^[[:space:]]*\[/ {
      h = $0
      sub(/[[:space:]]*#.*$/, "", h); sub(/^[[:space:]]+/, "", h); sub(/[[:space:]]+$/, "", h)
      if (h == "[tools]") { intools = 1; seen = 1; next }
      # [tools.foo] declares a tool the flat scan below would never see.
      if (h ~ /^\[tools\./) {
        printf "  %s:%d: sub-table %s; this reads flat keys only\n", FILENAME, FNR, h > "/dev/stderr"
        bad = 1
      }
      intools = 0
      next
    }
    !intools { next }
    {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      if (line == "" || line ~ /^#/) next
      if (line ~ /^"[^"]+"[[:space:]]*=/) {            # "backend:name" = ...
        k = line; sub(/^"/, "", k); sub(/"[[:space:]]*=.*$/, "", k); print k; n++; next
      }
      if (line ~ /^[A-Za-z0-9_-]+[[:space:]]*=/) {     # bare-key = ...
        k = line; sub(/[[:space:]]*=.*$/, "", k); print k; n++; next
      }
      printf "  %s:%d: unrecognised line in [tools]: %s\n", FILENAME, FNR, $0 > "/dev/stderr"
      bad = 1
    }
    END {
      if (n == 0 && !(optional && !seen)) {
        printf "  %s: [tools] yielded no keys; the table moved or the file is unreadable\n", FILENAME > "/dev/stderr"
        bad = 1
      }
      exit bad
    }
  ' "$1"
}

tools_map() {
  # Inventory key, then the commands it installs, which is not the key wherever
  # a backend prefix or a package name differs from the binary. A key missing
  # from this table fails below, so a tool added to [tools] cannot go
  # unasserted by being forgotten.
  #
  # Read off a real install rather than guessed: every tool here was installed
  # into a throwaway HOME on 2026-09-13 with mise 2026.9.6 and the binaries
  # listed. Only the commands a tool is wanted for are asserted, so node's
  # corepack, npm and npx are left out. java and rust were installed the same
  # way on 2026-11-03 with mise 2026.10.20. rust links its install dir to
  # ~/.cargo/bin, which holds rustup's proxies.
  #
  # An exception carries `-` in place of its commands and a reason after a #.
  # There are none. If this list ever reaches two or three, the rule that
  # everything must resolve is the thing that is wrong, not this table.
  cat <<'MAP'
node node
java java keytool
rust cargo rustc rustup rustfmt cargo-clippy rust-analyzer
marksman marksman
pi pi
MAP
}

tools_cmds() {
  # A key's command list, or non-zero when the key has no line at all. Field
  # one is the key, which is why keys must not contain spaces; none do.
  tools_map | awk -v k="$1" '$1 == k {
    $1 = ""; sub(/[[:space:]]*#.*$/, ""); sub(/^[[:space:]]+/, ""); print; f = 1
  } END { exit !f }'
}

# Drift first, and with no mise guard on it. This half reads two tracked files
# and nothing else, so gating it behind `command -v mise` would hand it the
# disease this block was written to cure: a check that has never once run on
# the machine it was written on.
tools_keys=$(tools_in config/mise/config.toml) || fail "tools: config/mise/config.toml"
work_keys=$(tools_in config/mise/config.work.toml optional) || fail "tools: config/mise/config.work.toml"
personal_keys=$(tools_in config/mise/config.personal.toml) || fail "tools: config/mise/config.personal.toml"
all_keys="$tools_keys${work_keys:+
$work_keys}
$personal_keys"

drift=
for key in $all_keys; do
  tools_cmds "$key" >/dev/null || drift="$drift
  $key is in [tools] with no line in tools_map; add the command it installs"
done
for mapped in $(tools_map | awk '{ print $1 }'); do
  printf '%s\n' "$all_keys" | grep -qxF -- "$mapped" \
    || drift="$drift
  $mapped is in tools_map but no longer in [tools]; delete the line"
done
if [ -n "$drift" ]; then
  fail "tools inventory$drift"
fi
ok "tools inventory ($(printf '%s\n' "$all_keys" | wc -l | tr -d ' ') tools)"

# Resolution. Skipped whole when mise is absent, because without mise nothing
# in [tools] can be installed and every assertion below would be noise.
if command -v mise >/dev/null 2>&1; then
  check_keys=$tools_keys
  if env_loads work && [ -n "$work_keys" ]; then
    check_keys="$check_keys
$work_keys"
  fi
  if env_loads personal; then
    check_keys="$check_keys
$personal_keys"
  fi

  missing= asserted=0 skipped=0
  for key in $check_keys; do
    cmds=$(tools_cmds "$key") || fail "tools: $key lost its map line mid-run"
    if [ "$cmds" = "-" ]; then
      skipped=$((skipped + 1))
      continue
    fi
    for cmd in $cmds; do
      # macOS ships java and keytool as stubs in /usr/bin that only offer a
      # JDK download, so a command found in the OS's own dirs does not count.
      found=$(command -v "$cmd" 2>/dev/null) || found=
      case $found in
        '')
          missing="$missing
  $key declares $cmd, which is not on PATH" ;;
        /usr/bin/* | /bin/* | /usr/sbin/* | /sbin/*)
          missing="$missing
  $key declares $cmd, and only the OS's $found is on PATH" ;;
        *) asserted=$((asserted + 1)) ;;
      esac
    done
  done
  [ -z "$missing" ] || fail "tools did not install:$missing"
  ok "tools resolve ($asserted commands, $skipped exceptions)"
else
  printf 'skip tools resolve: mise is not on PATH\n'
fi

# config.work.toml's rust entry says why both settings matter. Its
# postinstall sets them, but only a mise install of rust runs that, so a Mac
# that installed rust earlier misses them. Both answers come from
# settings.toml, with no network call.
if ! env_loads work; then
  printf 'skip rustup settings: the work overlay does not load\n'
elif ! command -v rustup >/dev/null 2>&1; then
  printf 'skip rustup settings: rustup is not on PATH\n'
else
  # stdout only, so a warning on stderr cannot pass for the answer.
  rustup_profile=$(rustup show profile 2>"$tmp_home/rustup-stderr") \
    || fail "rustup settings: rustup show profile failed: $(cat "$tmp_home/rustup-stderr")"
  [ "$rustup_profile" = minimal ] \
    || fail "rustup profile is $rustup_profile, not minimal; run rustup set profile minimal"
  # rustup has no getter for this, and `rustup set auto-self-update` with no
  # value turns it on, so this reads the file rustup writes. A missing key
  # means rustup's default, enable.
  rustup_home=$(rustup show home 2>"$tmp_home/rustup-stderr") \
    || fail "rustup settings: rustup show home failed: $(cat "$tmp_home/rustup-stderr")"
  rustup_update=$(yq -p toml -oy '.auto_self_update // "enable"' "$rustup_home/settings.toml") \
    || fail "rustup settings: yq could not read $rustup_home/settings.toml"
  [ "$rustup_update" = disable ] \
    || fail "rustup auto-self-update is $rustup_update, not disable; run rustup set auto-self-update disable"
  ok "rustup settings"
fi

# glab reads GLAB_CONFIG_DIR as given, so an unrendered "{{ env.HOME }}" would
# send its login to a relative directory named after the template. The temp
# HOME links both global files, so mise answers with what a work Mac merges.
# Offline, because mise env otherwise asks gitlab.com which version "latest"
# is; offline it warns and still renders.
if command -v mise >/dev/null 2>&1; then
  # Inside $tmp_home so the trap above already cleans it up.
  env_home=$tmp_home/work-env
  mkdir -p "$env_home/.config/mise"
  ln -s "$root/config/mise/config.toml" "$env_home/.config/mise/config.toml"
  ln -s "$root/config/mise/config.work.toml" "$env_home/.config/mise/config.work.toml"
  env_mise() { # $1: the env, then mise's arguments
    # A parent mise leaves __MISE_ENV_GIVEN and __MISE_ENV_SELECTED. When
    # MISE_ENV matches the given list, mise takes the parent's selection,
    # which is empty when miserc.toml chose work. The global config dir then
    # loads no overlay, and this HOME has no miserc.toml.
    (env_env=$1; shift
     unset XDG_CONFIG_HOME __MISE_ENV_GIVEN __MISE_ENV_SELECTED
     cd "$env_home"
     HOME=$env_home MISE_ENV=$env_env MISE_CEILING_PATHS=$env_home MISE_OFFLINE=1 \
       mise "$@" 2>"$env_home/stderr")
  }
  work_env=$(env_mise work env --json) \
    || fail "work env: mise env failed under the temp HOME: $(cat "$env_home/stderr")"
  # A run in the work block would replace config.toml's, so the work run must
  # equal the one a Mac without the overlay gets.
  env_tools_work=$(env_mise work tasks info update:tools --json) \
    || fail "work env: tasks info update:tools under work failed: $(cat "$env_home/stderr")"
  env_tools_base=$(env_mise "" tasks info update:tools --json) \
    || fail "work env: tasks info update:tools failed: $(cat "$env_home/stderr")"
  [ "$(printf '%s' "$env_tools_work" | jq -c '.depends_post | index("ca:refresh") != null')" = true ] \
    || fail "work env: update:tools does not run ca:refresh after it: $env_tools_work"
  [ "$(printf '%s\n%s\n' "$env_tools_work" "$env_tools_base" | jq -s -c '.[0].run == .[1].run and (.[0].run | length > 0)')" = true ] \
    || fail "work env: under work, update:tools' run is not config.toml's: $env_tools_work"
  # update:all finds its post-update tasks this way, so the deny check runs
  # there on the work Mac only.
  env_post_work=$(env_mise work tasks ls --global --name-only) \
    || fail "work env: tasks ls under work failed: $(cat "$env_home/stderr")"
  env_post_base=$(env_mise "" tasks ls --global --name-only) \
    || fail "work env: tasks ls failed: $(cat "$env_home/stderr")"
  printf '%s\n' "$env_post_work" | grep -qx 'post-update:claude-denies' \
    || fail "work env: update:all would not run post-update:claude-denies: $env_post_work"
  printf '%s\n' "$env_post_base" | grep -qx 'post-update:claude-denies' \
    && fail "work env: a Mac without the overlay gets post-update:claude-denies"
  env_denies_run=$(env_mise work tasks info post-update:claude-denies --json | jq -r '.run | join("\n")') \
    || fail "work env: tasks info post-update:claude-denies failed: $(cat "$env_home/stderr")"
  printf '%s' "$env_denies_run" | grep -q 'bin/check-claude-denies" "$repo/home/.claude/settings.work.json"' \
    || fail "work env: post-update:claude-denies does not check the work fragment: $env_denies_run"
  printf '%s\n' "$env_post_work" | grep -qx 'post-update:cursor' \
    || fail "work env: update:all would not run post-update:cursor: $env_post_work"
  printf '%s\n' "$env_post_base" | grep -qx 'post-update:cursor' \
    && fail "work env: a Mac without the overlay gets post-update:cursor"
  # The run text as mise holds it, run in check-cursor's temp HOME and against
  # its stubs. The model check's state file holds the version it last passed.
  env_cursor_run=$(env_mise work tasks info post-update:cursor --json | jq -r '.run | join("\n")') \
    || fail "work env: tasks info post-update:cursor failed: $(cat "$env_home/stderr")"
  env_cursor() { # $1: the state file's contents, or empty for no file
    chk_home 2
    if [ -n "$1" ]; then
      mkdir -p "$chk/home/.local/state/cursor-model-check"
      printf '%s' "$1" >"$chk/home/.local/state/cursor-model-check/version"
    fi
    HOME=$chk/home DOTFILES=$root PATH=$chk_cask:$chk/jq:/usr/bin:/bin \
      sh -o errexit -c "$env_cursor_run" >"$chk/out" 2>&1
  }
  env_cursor "  2026.12.15-stub
" || fail "work env: post-update:cursor failed on the checked version: $(cat "$chk/out")"
  [ -s "$chk/out" ] && fail "work env: post-update:cursor on the checked version printed: $(cat "$chk/out")"
  env_cursor "2026.12.10-old
" || fail "work env: post-update:cursor failed on a new version: $(cat "$chk/out")"
  [ "$(cat "$chk/out")" = "post-update:cursor: cursor-agent is now 2026.12.15-stub, and the last passing model check ran on 2026.12.10-old. Run the model check again." ] \
    || fail "work env: post-update:cursor on a new version printed: $(cat "$chk/out")"
  env_cursor "" || fail "work env: post-update:cursor failed with no state file: $(cat "$chk/out")"
  [ "$(cat "$chk/out")" = "post-update:cursor: no passing model check is recorded for cursor-agent 2026.12.15-stub. Run the model check." ] \
    || fail "work env: post-update:cursor with no state file printed: $(cat "$chk/out")"
  # A failed check fails the task, and the reminder still prints first.
  chk_home 3
  HOME=$chk/home DOTFILES=$root PATH=$chk_cask:$chk/jq:/usr/bin:/bin \
    sh -o errexit -c "$env_cursor_run" >"$chk/out" 2>&1 \
    && fail "work env: post-update:cursor passed on privacy mode 3"
  [ "$(head -n 1 "$chk/out")" = "post-update:cursor: no passing model check is recorded for cursor-agent 2026.12.15-stub. Run the model check." ] \
    || fail "work env: post-update:cursor on privacy mode 3 printed: $(cat "$chk/out")"
  grep -q 'privacy mode 3, not 1 or 2' "$chk/out" \
    || fail "work env: post-update:cursor did not run check-cursor: $(cat "$chk/out")"
  # mise appends the overlay's depends to config.toml's, so herdr's half runs
  # once and Cursor CLI's waits for it.
  env_agents_work=$(env_mise work tasks info setup-agents --json) \
    || fail "work env: tasks info setup-agents under work failed: $(cat "$env_home/stderr")"
  env_agents_base=$(env_mise "" tasks info setup-agents --json) \
    || fail "work env: tasks info setup-agents failed: $(cat "$env_home/stderr")"
  [ "$(printf '%s' "$env_agents_work" | jq -c '.depends | sort')" = '["setup-agents:cursor","setup-agents:herdr"]' ] \
    || fail "work env: under work, setup-agents depends on: $env_agents_work"
  [ "$(printf '%s' "$env_agents_base" | jq -c '.depends')" = '["setup-agents:herdr"]' ] \
    || fail "work env: without the overlay, setup-agents depends on: $env_agents_base"
  [ "$(printf '%s\n%s\n' "$env_agents_work" "$env_agents_base" | jq -s -c '.[0].run == .[1].run and (.[0].run | length > 0)')" = true ] \
    || fail "work env: under work, setup-agents' run is not config.toml's: $env_agents_work"
  env_agents_cursor=$(env_mise work tasks info setup-agents:cursor --json) \
    || fail "work env: tasks info setup-agents:cursor failed: $(cat "$env_home/stderr")"
  [ "$(printf '%s' "$env_agents_cursor" | jq -c '.depends')" = '["setup-agents:herdr"]' ] \
    || fail "work env: setup-agents:cursor depends on: $env_agents_cursor"
  # The overlay's list replaces config.toml's, so a lost node here stops node
  # reading .nvmrc on the work Mac only.
  env_idiomatic=$(env_mise work settings get idiomatic_version_file_enable_tools) \
    || fail "work env: settings get under work failed: $(cat "$env_home/stderr")"
  [ "$(printf '%s' "$env_idiomatic" | jq -c 'sort')" = '["node","rust"]' ] \
    || fail "work env: idiomatic_version_file_enable_tools is $env_idiomatic, not node and rust"
  # A lost line here sends gcloud's or Testkube's telemetry and update checks
  # again. bundle.pem's path is templated, so the CA line is checked apart.
  gcloud_testkube_env='{"CLOUDSDK_CORE_DISABLE_USAGE_REPORTING": "true",
    "CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK": "true",
    "CLOUDSDK_SURVEY_DISABLE_PROMPTS": "true", "DO_NOT_TRACK": "1",
    "TESTKUBE_DISABLE_UPDATE_CHECK": "1"}'
  WORK_ENV=$work_env WANT_DIR=$env_home/.config/glab-cli WANT_HOME=$env_home \
    GCLOUD_TESTKUBE_ENV=$gcloud_testkube_env python3 - <<'PY' || fail "work env"
import json, os, sys
env = json.loads(os.environ["WORK_ENV"])
gcloud_testkube_env = json.loads(os.environ["GCLOUD_TESTKUBE_ENV"])
errs = []
if env.get("GLAB_CONFIG_DIR") != os.environ["WANT_DIR"]:
    errs.append(f"GLAB_CONFIG_DIR renders to {env.get('GLAB_CONFIG_DIR')!r}, not {os.environ['WANT_DIR']!r}")
if env.get("GLAB_SEND_TELEMETRY") != "0":
    errs.append(f"GLAB_SEND_TELEMETRY renders to {env.get('GLAB_SEND_TELEMETRY')!r}, not '0'")
if env.get("AWS_CLI_AGENT_TOOLKIT_HINT_DISABLED") != "true":
    errs.append(f"AWS_CLI_AGENT_TOOLKIT_HINT_DISABLED renders to {env.get('AWS_CLI_AGENT_TOOLKIT_HINT_DISABLED')!r}, not 'true'")
# Node reads the Keychain. The file-based variables stay out. A missing file
# makes Apple's curl exit 77, and a JDK gets its CAs in its own cacerts.
if env.get("NODE_USE_SYSTEM_CA") != "1":
    errs.append(f"NODE_USE_SYSTEM_CA renders to {env.get('NODE_USE_SYSTEM_CA')!r}, not '1'")
# Gradle finds mise's JDKs through asdf's data dir.
want = os.environ["WANT_HOME"] + "/.local/share/mise"
if env.get("ASDF_DATA_DIR") != want:
    errs.append(f"ASDF_DATA_DIR renders to {env.get('ASDF_DATA_DIR')!r}, not {want!r}")
if env.get("CARGO_RESOLVER_INCOMPATIBLE_RUST_VERSIONS") != "fallback":
    errs.append(f"CARGO_RESOLVER_INCOMPATIBLE_RUST_VERSIONS renders to {env.get('CARGO_RESOLVER_INCOMPATIBLE_RUST_VERSIONS')!r}, not 'fallback'")
# A relative COLIMA_HOME would put the VM disk under whatever directory a
# shell started in.
colima = os.environ["WANT_HOME"] + "/.local/share/colima"
if env.get("COLIMA_HOME") != colima:
    errs.append(f"COLIMA_HOME renders to {env.get('COLIMA_HOME')!r}, not {colima!r}")
if env.get("DOCKER_HOST") != f"unix://{colima}/default/docker.sock":
    errs.append(f"DOCKER_HOST renders to {env.get('DOCKER_HOST')!r}, not unix://{colima}/default/docker.sock")
if env.get("TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE") != "/var/run/docker.sock":
    errs.append(f"TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE renders to {env.get('TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE')!r}, not '/var/run/docker.sock'")
# The AWS CLI reads this file in place of its own CA store, so extra.pem
# alone would fail every endpoint that a system root signs.
bundle = os.environ["WANT_HOME"] + "/.local/share/corporate-ca/bundle.pem"
if env.get("AWS_CA_BUNDLE") != bundle:
    errs.append(f"AWS_CA_BUNDLE renders to {env.get('AWS_CA_BUNDLE')!r}, not {bundle!r}")
for k, value in (("AWS_CLI_SESSION_ID_DISABLED", "true"), ("K6_NO_USAGE_REPORT", "true"),
                 ("K6_AUTO_EXTENSION_RESOLUTION", "false")):
    if env.get(k) != value:
        errs.append(f"{k} renders to {env.get(k)!r}, not {value!r}")
# gcloud's bundled store lacks the keychain CAs that bundle.pem holds.
if env.get("CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE") != bundle:
    errs.append(f"CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE renders to {env.get('CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE')!r}, not {bundle!r}")
for k, value in gcloud_testkube_env.items():
    if env.get(k) != value:
        errs.append(f"{k} renders to {env.get(k)!r}, not {value!r}")
# CLOUDSDK_CONFIG would move the ADC file the GKE login reads. The other two
# are an untested hidden property and logs that already sit in a denied dir.
for k in ("CLOUDSDK_CONFIG", "CLOUDSDK_CORE_CHECK_GCE_METADATA", "CLOUDSDK_CORE_DISABLE_FILE_LOGGING"):
    if k in env:
        errs.append(f"the work overlay sets {k}")
# prost-build finds protoc on PATH. PROTOC would pin one path for every repo.
# A global DOCKER_API_VERSION pins the CLI too, and TESTCONTAINERS_HOST_OVERRIDE
# stays per repo with it.
for k in ("NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "JAVA_TOOL_OPTIONS", "PROTOC",
          "DOCKER_API_VERSION", "TESTCONTAINERS_HOST_OVERRIDE"):
    if k in env:
        errs.append(f"the work overlay sets {k}")
for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PY
  # The work file loads only by name, so a personal Mac never aims docker at
  # a VM it does not have.
  personal_env=$(env_mise personal env --json) \
    || fail "work env: mise env under personal failed: $(cat "$env_home/stderr")"
  [ "$(printf '%s' "$personal_env" | jq 'has("DOCKER_HOST")')" = false ] \
    || fail "work env: MISE_ENV=personal renders DOCKER_HOST"
  base_env=$(env_mise "" env --json) \
    || fail "work env: mise env with no env failed: $(cat "$env_home/stderr")"
  leaked() { # $1: mise env --json output
    printf '%s' "$1" | jq -r --argjson k "$gcloud_testkube_env" \
      '. as $e | [$k | keys[], "CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE"] | map(select(. as $x | $e | has($x))) | join(" ")'
  }
  [ -z "$(leaked "$personal_env")" ] \
    || fail "work env: MISE_ENV=personal renders $(leaked "$personal_env"), which only the work overlay sets"
  [ -z "$(leaked "$base_env")" ] \
    || fail "work env: no MISE_ENV renders $(leaked "$base_env"), which only the work overlay sets"
  ok "work env"
else
  printf 'skip work env: mise is not on PATH\n'
fi

# mise decides whether setup-claude runs setup-claude:work, so this asks
# mise. Trust and the ceiling are pinned for the reasons the dry run gives.
# The personal env asks about setup-claude first, so a trust failure cannot
# pass as the missing task.
if command -v mise >/dev/null 2>&1; then
  wire_home=$tmp_home/setup-claude-wiring
  wire_state=$wire_home/.local/state/mise
  mkdir -p "$wire_home"
  wire_mise() { # $1: the env, then mise's arguments
    (wire_env=$1; shift
     # The parent mise's selection is dropped for the reason env_mise gives.
     unset XDG_CONFIG_HOME MISE_TRUSTED_CONFIG_PATHS __MISE_ENV_GIVEN __MISE_ENV_SELECTED
     HOME=$wire_home MISE_STATE_DIR=$wire_state MISE_CEILING_PATHS=$mise_ceiling MISE_OFFLINE=1 \
       MISE_ENV=$wire_env mise "$@" 2>"$wire_home/stderr")
  }
  wire_mise "" trust "$root/mise.toml" >/dev/null \
    || fail "setup-claude wiring: mise trust failed: $(cat "$wire_home/stderr")"
  wire_work=$(wire_mise work tasks info setup-claude --json) \
    || fail "setup-claude wiring: tasks info under work failed: $(cat "$wire_home/stderr")"
  wire_personal=$(wire_mise personal tasks info setup-claude --json) \
    || fail "setup-claude wiring: tasks info under personal failed: $(cat "$wire_home/stderr")"
  [ "$(printf '%s' "$wire_work" | jq -c '.depends_post | index("setup-claude:work") != null')" = true ] \
    || fail "setup-claude wiring: under work, setup-claude does not run setup-claude:work after it: $wire_work"
  # A run in the work block would replace mise.toml's, and an empty array
  # there leaves it alone, so the work run must equal the personal one.
  [ "$(printf '%s\n%s\n' "$wire_work" "$wire_personal" | jq -s -c '.[0].run == .[1].run and (.[0].run | length > 0)')" = true ] \
    || fail "setup-claude wiring: under work, setup-claude's run is not mise.toml's: $wire_work"
  [ "$(printf '%s' "$wire_personal" | jq -c '.depends_post | index("setup-claude:work")')" = null ] \
    || fail "setup-claude wiring: under personal, setup-claude runs setup-claude:work: $wire_personal"
  wire_mise personal tasks info setup-claude:work >/dev/null \
    && fail "setup-claude wiring: a personal Mac defines setup-claude:work"
  ok "setup-claude wiring"
  # Bootstrap's run holds setup-claude, so setup-cursor's merge reads the
  # Claude denies setup-claude:work just merged.
  wire_boot_work=$(wire_mise work tasks info bootstrap --json) \
    || fail "setup-cursor wiring: tasks info bootstrap under work failed: $(cat "$wire_home/stderr")"
  [ "$(printf '%s' "$wire_boot_work" | jq -c '.depends_post | (index("setup-docker") // -1) as $d | (index("setup-cursor") // -1) as $c | $d >= 0 and $c > $d')" = true ] \
    || fail "setup-cursor wiring: under work, bootstrap does not run setup-cursor after setup-docker: $wire_boot_work"
  wire_boot_personal=$(wire_mise personal tasks info bootstrap --json) \
    || fail "setup-cursor wiring: tasks info bootstrap under personal failed: $(cat "$wire_home/stderr")"
  [ "$(printf '%s' "$wire_boot_personal" | jq -c '.depends_post // [] | index("setup-cursor")')" = null ] \
    || fail "setup-cursor wiring: under personal, bootstrap runs setup-cursor: $wire_boot_personal"
  ok "setup-cursor wiring"
else
  printf 'skip setup-claude wiring: mise is not on PATH\n'
fi

# mise silently drops a setting key it does not know, so ask mise what the
# manifest sets. The temp HOME holds only the global file, and every
# variable that outranks it is unset. Offline for the reason "work env" gives.
if command -v mise >/dev/null 2>&1; then
  net_home=$tmp_home/mise-network
  mkdir -p "$net_home/.config/mise"
  ln -s "$root/config/mise/config.toml" "$net_home/.config/mise/config.toml"
  net_vars=$(env | grep -Eo '^(MISE_USE_VERSIONS_HOST[A-Z_]*|MISE_DISABLE_UPDATE_WARNING|AUBE_[A-Z_]*)=' \
    | tr -d =)
  net_mise() {
    (unset XDG_CONFIG_HOME MISE_GLOBAL_CONFIG_FILE MISE_GLOBAL_CONFIG_ROOT MISE_CONFIG_DIR MISE_ENV \
       MISE_TRUSTED_CONFIG_PATHS $net_vars
     cd "$net_home"
     HOME=$net_home MISE_CEILING_PATHS=$net_home MISE_OFFLINE=1 mise "$@" 2>>"$net_home/stderr")
  }
  for want in use_versions_host_track=false disable_update_warning=true use_versions_host=true; do
    got=$(net_mise settings get "${want%%=*}") \
      || fail "mise network: settings get ${want%%=*} failed: $(cat "$net_home/stderr")"
    [ "$got" = "${want#*=}" ] || fail "mise network: ${want%%=*} is $got, not ${want#*=}"
  done
  net_env=$(net_mise env --json) || fail "mise network: mise env failed: $(cat "$net_home/stderr")"
  NET_ENV=$net_env python3 - <<'PY' || fail "mise network"
import json, os, sys
env = json.loads(os.environ["NET_ENV"])
errs = []
# A value here has no effect on aube, for the reason .zshenv gives. Its
# switches live in .zshenv and install.sh.
for k in sorted(k for k in env if k.startswith("AUBE_")):
    errs.append(f"[env] sets {k}, which aube inside mise never sees")
for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PY
  ok "mise network"
else
  printf 'skip mise network: mise is not on PATH\n'
fi
