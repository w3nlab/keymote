"""Small, standalone release tool. Only the local HTML rehearsal is supported.

Runs in an isolated Python interpreter with no server credentials. It checks
the committed approval using a read-only connection, never accepts a command
or an output path from an agent, and writes a receipt before acknowledging.
"""

import fcntl
import hashlib
import json
import os
import re
import sqlite3
import sys
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from time import time


class Refused(Exception):
    pass


def digest(data):
    return hashlib.sha256(data).hexdigest()


def timestamp():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def identifier(value):
    if not re.fullmatch("[0-9a-f]{32}", value):
        raise Refused("RELEASE_NOT_AUTHORIZED")
    return value


def run_directory(root, task):
    if task.get("legacy", True):
        return root / "runs" / identifier(task["id"])
    return (
        root
        / "projects"
        / identifier(task["projectId"])
        / "teams"
        / identifier(task["teamId"])
        / "runs"
        / identifier(task["id"])
        / identifier(task["runId"])
    )


def release_directory(root, task):
    if task.get("legacy", True):
        return root / "rehearsal"
    return (
        root
        / "projects"
        / identifier(task["projectId"])
        / "rehearsal"
        / identifier(task["targetId"])
    )


def find_release(root, rid):
    """A receipt ID never selects an arbitrary path. Only a DB-bound target can be used."""
    identifier(rid)
    uri = (root / "tasks.sqlite3").as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        row = db.execute(
            "SELECT snapshot FROM tasks WHERE json_extract(snapshot,'$.artifact.approvalId')=?",
            (rid,),
        ).fetchone()
    if not row:
        raise Refused("RELEASE_NOT_AUTHORIZED")
    return release_directory(root, json.loads(row[0]))


def read_artifact(root, task):
    path = run_directory(root, task) / "preview.html"
    if path.resolve() != path or not path.is_file() or path.stat().st_size > 64000:
        raise Refused("ARTIFACT_CHANGED")
    data = path.read_bytes()
    if digest(data) != task["artifact"]["digest"]:
        raise Refused("ARTIFACT_CHANGED")
    return data


def healthy(path, expected):
    data = path.read_bytes()
    return digest(data) == expected and b"Build version: 1.0" in data


def save_receipt(folder, record):
    path = folder / (identifier(record["releaseId"]) + ".json")
    temp = path.with_suffix(".tmp")
    with temp.open("x") as out:
        json.dump(record, out)
        out.flush()
        os.fsync(out.fileno())
    temp.replace(path)


def active(folder):
    current = folder / "current.html"
    if not current.is_symlink():
        if current.exists():
            raise Refused("UNKNOWN_RELEASE")
        return None
    name = os.readlink(current)
    if not re.fullmatch(r"[0-9a-f]{32}\.html", name):
        raise Refused("UNKNOWN_RELEASE")
    return name


def switch(folder, target):
    current = folder / "current.html"
    if target is None:
        current.unlink()
        return
    link = folder / "switch.tmp"
    link.symlink_to(target)
    link.replace(current)


def restore(folder, receipt):
    if active(folder) != identifier(receipt["releaseId"]) + ".html":
        raise Refused("RELEASE_NOT_CURRENT")
    previous = receipt["previous"]
    if previous:
        if not re.fullmatch(r"[0-9a-f]{32}\.html", previous):
            raise Refused("UNKNOWN_RELEASE")
        old = folder / previous
        if old.is_symlink() or digest(old.read_bytes()) != receipt["previousDigest"]:
            raise Refused("ROLLBACK_UNSAFE")
    switch(folder, previous)
    receipt.update(status="rolled_back", rolledBackAt=timestamp())
    save_receipt(folder, receipt)
    return receipt


def authorized(root, tid, rid):
    uri = (root / "tasks.sqlite3").as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        row = db.execute(
            "SELECT snapshot FROM tasks WHERE id=? AND status='deploying'", (identifier(tid),)
        ).fetchone()
    if not row:
        raise Refused("RELEASE_NOT_AUTHORIZED")
    task = json.loads(row[0])
    check_binding(task, tid, rid)
    if task["expiresAt"] <= time():
        raise Refused("RELEASE_NOT_AUTHORIZED")
    return task


def check_binding(task, tid, rid):
    a, decision = task["artifact"], task["approval"]
    review = task["reviews"][-1]
    if (
        task["id"] != tid
        or task["mode"] != "rehearsal"
        or task["status"] != "deploying"
        or decision["decision"] != "approve"
        or not decision["actor"]
        or a["environment"] != "local-rehearsal"
        or rid != a["approvalId"]
        or task["commit"] != a["commit"]
        or not review["approved"]
        or review["commit"] != a["commit"]
        or review["validation"]["exitCode"] != 0
        or any(decision[k] != a[k] for k in ("approvalId", "commit", "digest", "environment"))
    ):
        raise Refused("RELEASE_NOT_AUTHORIZED")


def read_receipt(folder, rid):
    path = folder / (identifier(rid) + ".json")
    if folder.is_symlink() or path.is_symlink() or not path.is_file() or path.stat().st_size > 8192:
        raise Refused("RELEASE_UNCONFIRMED")
    record = json.loads(path.read_text())
    if record["releaseId"] != rid:
        raise Refused("RELEASE_UNCONFIRMED")
    return record


def verify_receipt(root, task):
    """Confirm the durable outcome, including a rollback whose ACK was lost."""
    rid = identifier(task["artifact"]["approvalId"])
    folder = release_directory(root, task)
    if folder.resolve() != folder:
        raise Refused("UNKNOWN_RELEASE")
    record = read_receipt(folder, rid)
    check_binding(task, record["taskId"], rid)
    if (
        record["actor"] != task["approval"]["actor"]
        or any(record[k] != task["artifact"][k] for k in ("commit", "digest", "environment"))
        or not record["time"]
    ):
        raise Refused("RELEASE_UNCONFIRMED")
    previous, prior = record["previous"], record["previousDigest"]
    if previous is None:
        if prior is not None:
            raise Refused("RELEASE_UNCONFIRMED")
    else:
        if not re.fullmatch(r"[0-9a-f]{32}\.html", previous) or previous == rid + ".html":
            raise Refused("RELEASE_UNCONFIRMED")
        old = folder / previous
        meta = read_receipt(folder, old.stem)
        if (
            old.is_symlink()
            or not old.is_file()
            or old.stat().st_size > 64000
            or meta["status"] != "succeeded"
            or meta["digest"] != prior
            or digest(old.read_bytes()) != prior
        ):
            raise Refused("ROLLBACK_UNSAFE")
    release = folder / (rid + ".html")
    if release.is_symlink() or not release.is_file() or release.stat().st_size > 64000:
        raise Refused("RELEASE_UNCONFIRMED")
    if (
        record["status"] == "succeeded"
        and record["healthy"] is True
        and active(folder) == release.name
        and healthy(release, record["digest"])
    ):
        return record
    if (
        record["status"] == "rolled_back"
        and record["healthy"] is False
        and record["rolledBackAt"]
        and active(folder) == previous
        and digest(release.read_bytes()) == record["digest"]
    ):
        return record
    raise Refused("RELEASE_UNCONFIRMED")


def deploy(root, tid, rid):
    folder = find_release(root, rid)
    if folder.resolve() != folder:
        raise Refused("UNKNOWN_RELEASE")
    folder.mkdir(mode=0o700, exist_ok=True, parents=True)
    with (folder / "deploy.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        receipt = folder / (identifier(rid) + ".json")
        if receipt.exists() or receipt.is_symlink():
            record = read_receipt(folder, rid)
            if record["taskId"] != tid:
                raise Refused("RELEASE_NOT_AUTHORIZED")
            return record
        task = authorized(root, tid, rid)
        if release_directory(root, task) != folder:
            raise Refused("RELEASE_NOT_AUTHORIZED")
        data = read_artifact(root, task)
        previous = active(folder)
        prior = None
        if previous:
            old = folder / previous
            meta = read_receipt(folder, old.stem)
            prior = meta["digest"]
            if (
                old.is_symlink()
                or meta["status"] != "succeeded"
                or digest(old.read_bytes()) != prior
            ):
                raise Refused("ROLLBACK_UNSAFE")
        release = folder / (rid + ".html")
        with release.open("xb") as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        release.chmod(0o400)
        record = {
            "taskId": tid,
            "releaseId": rid,
            "time": timestamp(),
            "commit": task["commit"],
            "environment": "local-rehearsal",
            "digest": digest(data),
            "previous": previous,
            "previousDigest": prior,
            "actor": task["approval"]["actor"],
        }
        switch(folder, release.name)
        try:
            passed = healthy(folder / "current.html", record["digest"])
        except OSError:
            passed = False
        record["healthy"] = passed
        if not passed:
            return restore(folder, record)
        record["status"] = "succeeded"
        try:
            save_receipt(folder, record)
        except OSError:
            # No acknowledgement when the permanent evidence could not be written.
            switch(folder, previous)
            raise
        return record


def rollback(root, rid):
    folder = find_release(root, rid)
    if folder.resolve() != folder:
        raise Refused("UNKNOWN_RELEASE")
    with (folder / "deploy.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        record = read_receipt(folder, rid)
        if record["status"] != "succeeded":
            raise Refused("RELEASE_NOT_CURRENT")
        return restore(folder, record)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        match sys.argv[1:]:
            case ["deploy", root, tid, rid]:
                result = deploy(Path(root).resolve(), tid, rid)
            case ["rollback", root, rid]:
                result = rollback(Path(root).resolve(), rid)
            case _:
                raise Refused("INVALID_COMMAND")
    except Refused as exc:
        print(json.dumps({"error": str(exc)}))
        sys.exit(1)
    except (OSError, sqlite3.Error, ValueError, KeyError, TypeError, IndexError):
        print(json.dumps({"error": "RELEASE_UNCONFIRMED"}))
        sys.exit(1)
    print(json.dumps(result))
