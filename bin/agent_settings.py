"""Read both agents' permission lists and merge them without replacing local approvals."""

import json
from pathlib import Path


TRACKED = Path(__file__).resolve().parent.parent / "home"
CLAUDE = Path.home() / ".claude/settings.json"


def invalid_number(value):
    raise ValueError("invalid JSON number")


def read(path, *, required=(), destination=False):
    try:
        raw = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        if destination and not path.is_symlink():
            return {}
        raise
    data = json.loads(raw, parse_constant=invalid_number)
    if not isinstance(data, dict) or not isinstance(data.get("permissions", {}), dict):
        raise ValueError("expected a settings object with an optional permissions object")
    permissions = data.get("permissions", {})
    for name in ("allow", "deny", "ask"):
        rules = permissions.get(name, [])
        if not isinstance(rules, list) or not all(isinstance(r, str) and r.strip() for r in rules):
            raise ValueError(f"expected a list of rules in permissions.{name}")
    for name in required:
        if name not in permissions:
            raise ValueError(f"missing permissions.{name}")
    return data


def fragment(relative, *required):
    path = TRACKED / relative
    try:
        return read(path, required=required)
    except OSError:
        raise SystemExit(f"Cannot read valid settings from {path}")
    except ValueError as error:
        raise SystemExit(f"Invalid settings in {path}: {error}")


def claude_fragments():
    shared = fragment(".claude/settings.shared.json", "allow", "deny")
    work = fragment(".claude/settings.work.json", "deny", "ask")
    return shared, work


def merge(path, *fragments):
    try:
        old = read(path, destination=True)
        permissions = old.get("permissions", {}).copy()
        merged = {**old, "permissions": permissions}
        for fragment in fragments:
            merged.update((k, v) for k, v in fragment.items() if k != "permissions")
            for name, rules in fragment["permissions"].items():
                if name not in ("allow", "deny", "ask"):
                    raise SystemExit(f"Unsupported permissions setting for {path}")
                existing = permissions.get(name, [])
                seen = set(existing)
                permissions[name] = existing + [r for r in dict.fromkeys(rules) if r not in seen]
        if merged != old:
            # Claude Code and herdr share the file. Keep its inode and mode.
            text = json.dumps(merged, indent=2, allow_nan=False) + "\n"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
    except (OSError, ValueError):
        raise SystemExit(f"Cannot read or merge settings at {path}")
