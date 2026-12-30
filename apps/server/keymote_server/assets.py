"""Resource boundaries shared by configuration, previews and task execution."""

import hashlib
import json
import os
import stat
from contextlib import ExitStack
from pathlib import PurePosixPath

from fastapi import HTTPException

from .tools import ToolFailure

ACTIONS = {
    "document": ["document.read", "document.write"],
    "folder": ["document.read", "document.write"],
    "report": ["report.read"],
    "database": ["data.read"],
    "repository": ["code.read", "code.write"],
    "server": ["server.check"],
    "application": ["application.submit"],
}
ADAPTERS = {
    "inline": {"document", "report"},
    "file": {"document", "folder", "report"},
    "git": {"repository"},
    "sample": {"repository"},
    "simulation": {"server", "application", "database"},
    "none": set(ACTIONS),
}
SENSITIVE = {"server.check", "application.submit"}


def invalid():
    raise HTTPException(422, "Invalid scope or policy")


def hidden():
    raise HTTPException(404, "Resource unavailable")


def denied():
    raise HTTPException(403, "Action not permitted")


def digest(value):
    return hashlib.sha256(
        json.dumps(value, sort_keys=True, ensure_ascii=False).encode()
    ).hexdigest()


def safe_path(name):
    path = PurePosixPath(name)
    if (
        not path.parts
        or len(path.parts) > 16
        or path.is_absolute()
        or str(path) != name
        or any(part.startswith((".", "-")) for part in path.parts)
        or any(c in name for c in "\x00\r\n\t:\\*?[]")
    ):
        invalid()
    return path


def validate_asset(kind, adapter, reference, content):
    if kind not in ADAPTERS[adapter]:
        invalid()
    if adapter in {"file", "git"}:
        safe_path(reference)
    elif reference:
        invalid()
    if adapter == "inline":
        if not content or len(content.encode()) > 32000 or "\x00" in content:
            invalid()
    elif content:
        invalid()


def validate_binding(asset, scope, actions, approvals):
    if not set(approvals) <= set(actions) <= set(ACTIONS[asset["kind"]]):
        invalid()
    if len(actions) != len(set(actions)) or len(approvals) != len(set(approvals)):
        invalid()
    if any(c in scope for c in "\r\n\x00"):
        invalid()
    if asset["adapter"] == "git" or (asset["adapter"] == "file" and asset["kind"] == "folder"):
        safe_path(scope)
    if asset["adapter"] == "sample" and scope != "index.html":
        invalid()


def available(config, asset):
    if not asset["enabled"] or asset["adapter"] == "none":
        return False
    return asset["adapter"] not in {"file", "git"} or config.asset_dir is not None


def public_asset(config, asset):
    return {k: asset[k] for k in ("id", "name", "kind", "adapter", "version")} | {
        "enabled": bool(asset["enabled"]),
        "available": available(config, asset),
        "actions": ACTIONS[asset["kind"]],
    }


def read_file(config, asset, binding):
    # Open each component relative to the previous descriptor, never following
    # symlinks. A binding to a directory still specifies exactly one file.
    if not config.asset_dir:
        raise ToolFailure("ASSET_UNAVAILABLE")
    relative = safe_path(asset["reference"])
    if asset["kind"] == "folder":
        relative = relative / safe_path(binding["scope"])
    with ExitStack() as stack:

        def open_part(name, parent, folder):
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | (os.O_DIRECTORY if folder else 0)
            fd = os.open(name, flags, dir_fd=parent)
            stack.callback(os.close, fd)
            return fd

        try:
            directory = open_part(config.asset_dir, None, True)
            for part in relative.parts[:-1]:
                directory = open_part(part, directory, True)
            fd = open_part(relative.name, directory, False)
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > 32000:
                raise ToolFailure("FILE_LIMIT")
            raw = os.read(fd, 32001)
            if len(raw) != info.st_size or b"\x00" in raw:
                raise ToolFailure("FILE_LIMIT")
            return raw.decode()
        except (OSError, UnicodeError) as exc:
            raise ToolFailure("ASSET_UNAVAILABLE") from exc


def effective(team, binding, grant):
    """Actions are sets, approvals are constraints, deny always takes precedence."""
    if not team["enabled"] or not binding["active"] or not binding["enabled"] or not grant:
        return []
    allowed = set(binding["allowedActions"]) & set(grant["allow"]) - set(grant["deny"])
    required = set(binding["approvalActions"]) | set(grant["approval"]) | SENSITIVE
    rules = {r["roleId"]: r for r in grant["roles"]}
    result = []
    for role in team["roles"]:
        rule = rules.get(role["id"])
        if not rule:
            continue
        actions = allowed & set(rule["allow"]) - set(rule["deny"])
        for action in sorted(actions):
            category = "read" if action.endswith(".read") else "write"
            if category not in role["tools"]:
                continue
            result.append(
                {
                    "roleId": role["id"],
                    "roleName": role["name"],
                    "action": action,
                    "approval": action in required or action in rule["approval"],
                }
            )
    return result


def restrict_roles(policy, roles):
    tools = {r["id"]: set(r["tools"]) for r in roles}
    policy["roles"] = [r for r in policy["roles"] if r["roleId"] in tools]
    for rule in policy["roles"]:
        rule["allow"] = [
            a
            for a in rule["allow"]
            if ("read" if a.endswith(".read") else "write") in tools[rule["roleId"]]
        ]
        rule["approval"] = [a for a in rule["approval"] if a in rule["allow"]]
    return policy


def normalize_grant(team, binding, change):
    if team["legacy"] or not team["enabled"] or not binding["active"] or not binding["enabled"]:
        denied()
    if not set(change.allow) <= set(binding["allowedActions"]) or not set(change.deny) <= set(
        ACTIONS[binding["kind"]]
    ):
        invalid()
    data = change.model_dump()
    if change.roles is None:
        # Materialize only the role IDs present now. Template upgrades get no rights.
        data["roles"] = [
            {"roleId": r["id"], "allow": change.allow, "deny": [], "approval": []}
            for r in team["roles"]
        ]
    ids = {r["id"] for r in team["roles"]}
    seen = set()
    for r in data["roles"]:
        key = r["roleId"]
        if key not in ids or key in seen:
            invalid()
        if not set(r["allow"]) <= set(change.allow) or not set(r["deny"]) <= set(
            ACTIONS[binding["kind"]]
        ):
            invalid()
        seen.add(key)
    return restrict_roles(data, team["roles"])
