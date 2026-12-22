"""Exercise the setup tasks in the disposable checkout and command stubs from smoke.sh."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


root = Path(__file__).resolve().parents[1]
wire = Path(os.environ["WIRE"])
repo = wire / "repo"
assert Path.cwd() == repo and not repo.samefile(root)
shared = repo / "home/.claude/settings.shared.json"
work = repo / "home/.claude/settings.work.json"
fragment = repo / "home/.config/cursor/cli-config.work.json"
managed = wire / "managed"
assert Path(os.environ["MERGE_CURSOR_MANAGED_DIR"]) == managed
base = managed / "managed-settings.json"
dropins = managed / "managed-settings.d"
policy = dropins / "rules.json"
claude = Path(".claude/settings.json")
cursor = Path(".config/cursor/cli-config.json")


def load(path):
    return json.loads(path.read_text())


def put(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data))


def snapshot(path):
    if not path.exists():
        return None
    stat = path.stat()
    return path.read_bytes(), stat.st_ino, stat.st_mode, stat.st_mtime_ns


def setup(home, task, failure=None):
    env = dict(os.environ, HOME=str(home), MISE_TRUSTED_CONFIG_PATHS=str(repo))
    plugins = home / "plugin-calls"
    before = snapshot(plugins)
    result = subprocess.run([env["REAL_MISE"], "run", task], env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    assert not (home / "model-attempt").exists()
    if task == "setup-cursor":
        assert snapshot(plugins) == before, "Cursor setup ran plugin setup"
    if failure:
        assert result.returncode, f"{task} accepted {failure}"
    elif result.returncode:
        raise SystemExit(f"{task} failed: {result.stdout}")
    return result.stdout


def check_rules(actual, expected):
    assert set(actual) == expected, "permissions differ from the source set"
    assert len(actual) == len(expected), "duplicate permission"


def expected_tracked(rules):
    result = set()
    for rule in rules:
        if rule == "ReportFindings" or rule.startswith("mcp__claude_ai_Slack__"):
            continue
        if rule.startswith("mcp__"):
            _, connector, tool = rule.split("__", 2)
            key = connector.removeprefix("claude_ai_").removesuffix("_Cloud").lower()
            result.add(f"Mcp({key}:{tool})")
        elif rule.startswith(("Read(", "Edit(")):
            action, pattern = rule.replace("Edit(", "Write(", 1).split("(", 1)
            prefix = "" if pattern[0] in "~/" else "**/"
            result.add(f"{action}({prefix}{pattern}")
        else:
            assert rule.startswith("Bash(")
            result.add(rule)
    return result


for path in (shared, work, fragment):
    shutil.copy(root / path.relative_to(repo), path)
shared_settings, work_settings = load(shared), load(work)
tracked = set(shared_settings["permissions"]["deny"]) | set(work_settings["permissions"]["deny"])
asks = set(work_settings["permissions"]["ask"])
servers = load(repo / "home/.cursor/mcp.json")
assert set(servers) == {"mcpServers"}
for server in servers["mcpServers"].values():
    assert set(server) == {"url"} and server["url"].startswith("https://")

put(base, {"permissions": {"deny": ["Bash(sample *)", "Read(~/fixture)", "Edit(/example)"],
                           "allow": ["Bash(allowed)"], "ask": ["Read(ask)"]}})
put(policy, {"permissions": {"deny": [
    "Bash(sample *)", "Bash(* | bash)", "Bash(* | sh)", "Bash(* | zsh)",
    "Read(/sample)", "Read(relative)", "Edit(~/record)", "Edit(relative)",
    "mcp__claude_ai_Linear__Sample", "mcp__claude_ai_Grafana_Cloud__sample",
    "mcp__claude_ai_Notion__sample-*", "mcp__claude_ai_Slack__ignore", "ReportFindings",
]}})
put(dropins / "other.json", {"env": {}})
(dropins / "notes.txt").write_text("not JSON")
expected = expected_tracked(tracked) | {
    "Bash(sample *)", "Read(~/fixture)", "Write(/example)", "Shell(bash:)", "Shell(sh:)",
    "Shell(zsh:)", "Read(/sample)", "Read(**/relative)", "Write(~/record)", "Write(**/relative)",
    "Mcp(linear:Sample)", "Mcp(grafana:sample)", "Mcp(notion:sample-*)",
}

home = Path(tempfile.mkdtemp(dir=wire))
setup(home, "setup-claude")
assert (home / "market").exists() and (home / "plugins").exists()
merged = load(home / claude)
check_rules(merged["permissions"]["deny"], tracked)
check_rules(merged["permissions"]["ask"], asks)
assert merged["permissions"]["allow"] == []
for key, value in shared_settings.items():
    if key != "permissions":
        assert merged[key] == value

# A clean Cursor file must include local Claude denies even without an allow list.
user = merged["permissions"]
del user["allow"]
user["deny"] += ["Bash(local *)", "Read(~/local)", "Edit(local)", "Read(relative)"]
user["ask"].append("Bash(ask)")
user["defaultMode"] = "auto"
merged["theme"] = "light"
put(home / claude, merged)
expected.update({"Bash(local *)", "Read(~/local)", "Write(**/local)"})
assert "cursor-agent login" in setup(home, "setup-cursor")
config = load(home / cursor)
assert config["channel"] == "static" and config["approvalMode"] == "auto-review"
check_rules(config["permissions"]["deny"], expected)
worktree = "Write(~/projects/**/*.worktrees/**)"
check_rules(config["permissions"]["allow"], {worktree})
assert "ask" not in config["permissions"]
for rule in expected:
    if rule.startswith("Mcp("):
        assert rule[4:].split(":")[0] in servers["mcpServers"]

saved_base = base.read_bytes()
put(base, {"env": {}})
put(dropins / "second.json", {"permissions": {"deny": ["Edit(second)"]}})
before = snapshot(home / claude)
setup(home, "setup-cursor")
assert snapshot(home / claude) == before
expected.add("Write(**/second)")
check_rules(load(home / cursor)["permissions"]["deny"], expected)
base.write_bytes(saved_base)

user["allow"] = ["Bash(local-ok)"]
user["deny"].remove(shared_settings["permissions"]["deny"][0])
put(home / claude, merged)
before = snapshot(home / cursor)
assert "mise run setup-claude" in setup(home, "setup-cursor", "one missing tracked deny")
assert snapshot(home / cursor) == before
config["permissions"]["allow"].append("Shell(local-ok)")
config["permissions"]["deny"] = ["Read(stale)", "Bash(sample *)"]
config["privacyCache"] = {"privacyMode": 2}
config["approvalMode"] = "unrestricted"
put(home / cursor, config)
for path, task in ((home / claude, "setup-claude"), (home / cursor, "setup-cursor")):
    path.chmod(0o640)
    inode = path.stat().st_ino
    setup(home, task)
    assert path.stat().st_ino == inode and path.stat().st_mode & 0o777 == 0o640
    os.utime(path, (1, 1))
    before = snapshot(path)
    setup(home, task)
    assert snapshot(path) == before, f"{task} rewrote unchanged settings"
calls = (home / "plugin-calls").read_text().splitlines()
assert sum("marketplace add" in call for call in calls) == 1
assert sum("plugin install" in call for call in calls) == 1
again = load(home / claude)
assert again["theme"] == "light" and again["permissions"]["defaultMode"] == "auto"
check_rules(again["permissions"]["allow"], {"Bash(local-ok)"})
check_rules(again["permissions"]["ask"], asks | {"Bash(ask)"})
check_rules(again["permissions"]["deny"], tracked | set(user["deny"]))
again = load(home / cursor)
assert again["privacyCache"] == config["privacyCache"] and again["approvalMode"] == "auto-review"
check_rules(again["permissions"]["allow"], {worktree, "Shell(local-ok)"})
check_rules(again["permissions"]["deny"], expected | {"Read(stale)"})
again["privacyCache"]["privacyMode"] = 3
put(home / cursor, again)
assert "privacy mode" in setup(home, "setup-cursor", "privacy mode 3")


def reject(task, reason, *, source=None, contents=None, retry=False):
    destination = claude if task == "setup-claude" else cursor
    for existing in (False, True):
        case = Path(tempfile.mkdtemp(dir=wire))
        if task == "setup-cursor":
            shutil.copytree(home / ".claude", case / ".claude")
        if existing:
            put(case / destination, {"local": True, "permissions": {"deny": ["Read(stale)"]}})
        if source is not None:
            target = case / source
            if contents is None:
                target.unlink()
            else:
                target.write_text(contents)
        before = snapshot(case / destination)
        output = setup(case, task, reason)
        assert snapshot(case / destination) == before, f"{task} wrote settings with {reason}"
        if retry:
            assert "mise run setup-claude" in output, reason


for path, tasks, invalid in (
    (shared, ("setup-claude", "setup-cursor"), '{"permissions":{"deny":[]}}'),
    (work, ("setup-claude", "setup-cursor"), '{"permissions":{"deny":[]}}'),
    (fragment, ("setup-cursor",), '{"permissions":{"allow":{}}}'),
    (base, ("setup-cursor",), '{"permissions":{"deny":[false]}}'),
    (policy, ("setup-cursor",), '{"permissions":null}'),
):
    saved = path.read_bytes()
    path.unlink()
    for task in tasks:
        if path != policy:
            reject(task, f"missing {path.name}")
        for bad in ("", "{", "[]", invalid):
            path.write_text(bad)
            reject(task, f"invalid {path.name}")
        path.unlink()
    path.write_bytes(saved)

for contents in (None, "", "{", load(work), load(shared), {"permissions": {"deny": "bad"}}):
    text = json.dumps(contents) if isinstance(contents, dict) else contents
    reject("setup-cursor", "missing or stale Claude settings", source=claude, contents=text, retry=True)

for rule in ("Unknown(sample)", "mcp__claude_ai_Unknown__sample"):
    bad_user = load(home / claude)
    bad_user["permissions"]["deny"].append(rule)
    reject("setup-cursor", "unsupported user rule", source=claude, contents=json.dumps(bad_user))

for task, dest in (("setup-claude", claude), ("setup-cursor", cursor)):
    saved = (home / dest).read_bytes()
    for bad in ("", "{", '{"permissions":{"allow":false}}'):
        (home / dest).write_text(bad)
        before = snapshot(home / dest)
        setup(home, task, "invalid destination")
        assert snapshot(home / dest) == before
    (home / dest).write_bytes(saved)

dropins.rename(managed / "saved")
reject("setup-cursor", "missing drop-in directory")
(managed / "saved").rename(dropins)
policy.unlink()
policy.symlink_to(dropins / "missing")
reject("setup-cursor", "unreadable drop-in")
policy.unlink()
put(base, {"permissions": {"allow": ["Read(sample)"]}})
(dropins / "second.json").unlink()
reject("setup-cursor", "unrelated files alone")
for rule in ("Unknown(sample)", "mcp__claude_ai_Unknown__sample"):
    put(policy, {"permissions": {"deny": [rule]}})
    reject("setup-cursor", "unsupported managed rule")
