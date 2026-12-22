"""Exercise the standalone task with real Git and no network or Claude Code install."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


root = Path(__file__).resolve().parents[1]
wire = Path(os.environ["WIRE"])
repo = wire / "repo"
assert Path.cwd() == repo and not repo.samefile(root)
home = Path(tempfile.mkdtemp(dir=wire))
source = wire / "upstream"
source.mkdir()
skills = home / ".cursor/skills"
pin = Path("config/cursor-skills.rev")
assert re.fullmatch("[0-9a-f]{40}", (root / pin).read_text().strip())
pin.parent.mkdir(exist_ok=True)
shutil.copy(root / "bin/setup-cursor-skills", "bin")
env = dict(os.environ, HOME=str(home), MISE_TRUSTED_CONFIG_PATHS=str(repo),
           GIT_CONFIG_NOSYSTEM="1", GIT_ALLOW_PROTOCOL="file")


def git(directory, *args):
    return subprocess.check_output(["git", *args], cwd=directory, env=env, text=True).strip()


def commit(*exports):
    manifest.write_text(json.dumps({"skills": exports}))
    git(source, "add", ".")
    git(source, "-c", "user.name=Test", "-c", "user.email=fixture", "commit", "-qm", "fixture")
    return git(source, "rev-parse", "HEAD")


def snapshot():
    return {p.name: (p.lstat().st_ino, p.lstat().st_mtime_ns,
                     os.readlink(p) if p.is_symlink() else None) for p in skills.iterdir()}


def setup(revision, reject=None):
    pin.write_text(revision + "\n")
    if reject:
        before = snapshot()
    result = subprocess.run([env["REAL_MISE"], "run", "setup-cursor-skills"], env=env,
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    assert not (home / "plugin-calls").exists() and not (home / "model-attempt").exists()
    if reject:
        assert result.returncode and reject in result.stdout, result.stdout
        assert snapshot() == before, result.stdout
        assert (skills / "keep/helper").read_text() == "first"
    else:
        assert result.returncode == 0, result.stdout
    return result.stdout


git(source, "init", "-q")
git(source, "config", "--global", f"url.{source.as_uri()}.insteadOf",
    "https://github.com/mattpocock/skills.git")
manifest = source / ".claude-plugin/plugin.json"
manifest.parent.mkdir()
keep = "./skills/group/keep"
removed = "./skills/group/removed"
added = "./skills/group/added"
duplicate = "./skills/other/keep"
for entry in (keep, removed, added, duplicate, "./skills/hidden"):
    folder = source / entry
    folder.mkdir(parents=True)
    (folder / "SKILL.md").write_text(f"---\nname: {folder.name}\n---\n")
helper = source / keep / "helper"
helper.write_text("first")
first = commit(keep, removed)
helper.write_text("second")
second = commit(keep, added)

setup(first)
assert set(snapshot()) == {"keep", "removed"}
checkout = (skills / "keep").resolve().parents[2]
assert checkout.is_relative_to(home / ".local/share/dotfiles")
assert git(checkout, "rev-parse", "HEAD") == first
for entry in (keep, removed):
    assert (skills / Path(entry).name).readlink() == checkout / entry
assert (skills / "keep/helper").read_text() == "first"
before = snapshot()
offline = source.rename(wire / "offline")
setup(first)
assert snapshot() == before
offline.rename(source)

neighbor = skills / "local"
neighbor.write_text("untouched")
stale = skills / "stale"
stale.symlink_to("missing")
setup("0" * 40, reject="0" * 40)
setup(commit(keep, "./skills/group/missing"), reject="missing")
setup(commit(keep, "./skills/../group/escape"), reject="escape")
setup(commit(keep, duplicate), reject="keep")
(source / added / "SKILL.md").write_text("---\nname: keep\n---\n")
setup(commit(keep, added), reject="added")
(source / added / "helper").write_text("keep the folder in Git")
(source / added / "SKILL.md").unlink()
setup(commit(keep, added), reject="SKILL.md")
(source / added / "SKILL.md").symlink_to("../../group/keep/SKILL.md")
setup(commit(keep, added), reject="SKILL.md")

collision = skills / "added"
collision.mkdir()
setup(second, reject="added")
collision.rmdir()
collision.symlink_to(checkout / added)
setup(second, reject="added")
collision.unlink()
collision.symlink_to("missing")
setup(second, reject="added")
collision.unlink()

old = (skills / "removed").readlink()
output = setup(second)
assert "removed" in output and "stale" in output
assert (skills / "removed").readlink() == old and (old / "SKILL.md").is_file()
assert stale.readlink() == Path("missing") and neighbor.read_text() == "untouched"
assert (skills / "keep/helper").read_text() == "second"
new = (skills / "keep").resolve().parents[2]
assert git(new, "rev-parse", "HEAD") == second
assert collision.readlink() == new / added
setup(first)
collision.unlink()
collision.symlink_to(home / "work")
setup(second, reject="added")
collision.unlink()
(new / keep / "helper").write_text("modified")
setup(second, reject="helper")
(new / keep / "helper").write_text("second")
git(new, "fetch", "-q", "--depth=1", source.as_uri(), first)
git(new, "switch", "-q", "--detach", "FETCH_HEAD")
setup(second, reject=second)
