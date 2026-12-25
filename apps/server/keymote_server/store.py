"""One SQLite writer, one process. No await inside a state transition."""

import asyncio
import json
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

TERMINAL = {"succeeded", "failed", "cancelled", "rejected", "revoked", "expired", "needs_attention"}
WAITING = {"awaiting_approval", "awaiting_device"}


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def encode(data):
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"))


class Conflict(Exception):
    pass


class Store:
    def __init__(self, path: Path):
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.root = path.parent
        self.db = sqlite3.connect(path)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA foreign_keys=ON")
        version = self.db.execute("PRAGMA user_version").fetchone()[0]
        if version > 1:
            raise RuntimeError("Database is newer than this server")
        if version == 0:
            self.db.executescript("""
                BEGIN IMMEDIATE;
                CREATE TABLE tasks(
                    ordinal INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE,
                    owner TEXT NOT NULL, request_key TEXT NOT NULL, project TEXT NOT NULL,
                    status TEXT NOT NULL, snapshot TEXT NOT NULL,
                    UNIQUE(owner,request_key)
                );
                CREATE INDEX task_queue ON tasks(status, ordinal);
                CREATE INDEX task_project ON tasks(project, ordinal);
                CREATE TABLE events(
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    task TEXT NOT NULL REFERENCES tasks(id), seq INTEGER NOT NULL,
                    project TEXT NOT NULL, body TEXT NOT NULL, UNIQUE(task,seq)
                );
                CREATE INDEX project_events ON events(project,id);
                PRAGMA user_version=1;
                COMMIT;
            """)
        self.changed = asyncio.Event()

    def get(self, task_id):
        row = self.db.execute("SELECT snapshot FROM tasks WHERE id=?", (task_id,)).fetchone()
        return json.loads(row[0]) if row else None

    def list_tasks(self, project, before=None, limit=50, status=None, prefix=None):
        where, extra = "", ()
        if status == "active":
            extra = tuple(sorted(TERMINAL))
            where = " AND status NOT IN (" + ",".join("?" for _ in extra) + ")"
        elif status:
            where, extra = " AND status=?", (status,)
        if prefix:
            where += " AND id>=? AND id<?"
            extra += (prefix, prefix + "g")
        rows = self.db.execute(
            "SELECT ordinal, snapshot FROM tasks WHERE project=? AND ordinal<?"
            + where
            + " ORDER BY ordinal DESC LIMIT ?",
            (project, before or 2**63 - 1, *extra, limit + 1),
        ).fetchall()
        cursor = self.db.execute("SELECT coalesce(max(id),0) FROM events").fetchone()[0]
        return {
            "items": [json.loads(r["snapshot"]) for r in rows[:limit]],
            "next": rows[limit - 1]["ordinal"] if len(rows) > limit else None,
            "cursor": cursor,
        }

    def create(
        self,
        owner,
        key,
        project,
        prompt,
        source,
        mode,
        present=False,
        origin=None,
        *,
        execution_key=None,
    ):
        with self.db:
            row = self.db.execute(
                "SELECT snapshot FROM tasks WHERE owner=? AND request_key=?", (owner, key)
            ).fetchone()
            inputs = dict(
                project=project, prompt=prompt, source=source, mode=mode, presentOnMac=present
            )
            if origin:
                inputs["telegram"] = origin
            if row:
                old = json.loads(row[0])
                if any(old.get(k, False) != value for k, value in inputs.items()):
                    raise Conflict("Idempotency key was already used for different input")
                return old
            task = dict(
                id=uuid4().hex,
                runId=uuid4().hex,
                owner=owner,
                executionKey=execution_key,
                seq=0,
                createdAt=now(),
                status="queued",
                output="",
                steps=[],
                **inputs,
            )
            self.db.execute(
                "INSERT INTO tasks(id,owner,request_key,project,status,snapshot) VALUES(?,?,?,?,?,?)",
                (task["id"], owner, key, project, "queued", "{}"),
            )
            self._append(task, {"type": "CUSTOM", "name": "task.status", "value": "queued"})
        return task

    def _append(self, task, event):
        task["seq"] += 1
        task["updatedAt"] = now()
        body = dict(
            version=1,
            taskId=task["id"],
            runId=task["runId"],
            seq=task["seq"],
            time=task["updatedAt"],
            status=task["status"],
            project=task["project"],
            event=event,
        )
        self.db.execute(
            "UPDATE tasks SET status=?, snapshot=? WHERE id=?",
            (task["status"], encode(task), task["id"]),
        )
        self.db.execute(
            "INSERT INTO events(task,seq,project,body) VALUES(?,?,?,?)",
            (task["id"], task["seq"], task["project"], encode(body)),
        )
        self.changed.set()
        self.changed = asyncio.Event()

    def update(self, task_id, *, status=None, event=None, expected=None, **changes):
        with self.db:
            task = self.get(task_id)
            if (
                task is None
                or task["status"] in TERMINAL
                or (expected and task["status"] != expected)
            ):
                raise Conflict("Task has already changed")
            if status:
                timestamp = now()
                previous = task["steps"][-1] if task["steps"] else None
                start = previous["time"] if previous else task["createdAt"]
                elapsed = datetime.fromisoformat(timestamp) - datetime.fromisoformat(start)
                ms = max(0, round(elapsed.total_seconds() * 1000))
                if previous:
                    previous["durationMs"] = ms
                else:
                    task["queueMs"] = ms
                task["status"] = status
                task["steps"].append({"status": status, "time": timestamp})
            if event and event["type"] == "TEXT_MESSAGE_CONTENT":
                task["output"] += event["delta"]
            task.update(changes)
            self._append(
                task,
                event
                or {
                    "type": "CUSTOM",
                    "name": "task.status" if status else "task.updated",
                    "value": task["status"],
                },
            )
        return task

    def events(self, project, task_id, after, limit=128):
        if task_id:
            rows = self.db.execute(
                "SELECT id,body FROM events WHERE project=? AND task=? AND seq>? ORDER BY seq LIMIT ?",
                (project, task_id, after, limit),
            )
        else:
            rows = self.db.execute(
                "SELECT id,body FROM events WHERE project=? AND id>? ORDER BY id LIMIT ?",
                (project, after, limit),
            )
        return [dict(id=r["id"], **json.loads(r["body"])) for r in rows]

    def next_task(self):
        for status in ("approved", "queued"):
            row = self.db.execute(
                "SELECT snapshot FROM tasks WHERE status=? ORDER BY ordinal LIMIT 1", (status,)
            ).fetchone()
            if row:
                return json.loads(row[0])
        return None

    def pending(self, status):
        rows = self.db.execute(
            "SELECT snapshot FROM tasks WHERE status=? ORDER BY ordinal", (status,)
        )
        return [json.loads(row[0]) for row in rows]

    def metrics(self, project, after):
        """Small project-level aggregates only. Missing measurements stay null."""
        row = self.db.execute(
            """SELECT count(*) AS tasks, count(*) FILTER (WHERE status='queued') AS queued,
                count(*) FILTER (WHERE status='awaiting_approval') AS awaitingApproval,
                max(unixepoch() - unixepoch(json_extract(snapshot,'$.updatedAt')))
                    FILTER (WHERE status='awaiting_approval') AS oldestApprovalSeconds,
                round(avg(json_extract(snapshot,'$.queueMs'))) AS meanQueueMs,
                coalesce(sum(max(0, coalesce(json_extract(snapshot,'$.attempt'),1)-1)),0)
                    AS reworks,
                cast(count(*) FILTER (WHERE status IN ('failed','needs_attention')) AS REAL)
                  / nullif(count(*) FILTER (WHERE status IN ('succeeded','failed','needs_attention')),0)
                    AS failureRate
            FROM tasks WHERE project=?""",
            (project,),
        ).fetchone()
        usage = self.db.execute(
            """SELECT count(*) AS cliCalls,
                    sum(json_extract(call.value,'$.tokens.input_tokens')) AS knownCLIInputTokens,
                    sum(json_extract(call.value,'$.tokens.output_tokens')) AS knownCLIOutputTokens,
                    count(*) FILTER (WHERE json_extract(call.value,'$.tokens.input_tokens') IS NULL
                      OR json_extract(call.value,'$.tokens.output_tokens') IS NULL) AS unmeteredCalls
               FROM tasks, json_each(tasks.snapshot,'$.sessions') AS call WHERE project=?""",
            (project,),
        ).fetchone()
        count = None
        if after is not None:
            count = self.db.execute(
                "SELECT count(*) FROM events WHERE project=? AND id>?", (project, after)
            ).fetchone()[0]
        return dict(row) | dict(usage) | {"eventsAfterCursor": count}

    def recover(self):
        # Never retry a partially executed tool or release after a crash.
        for row in self.db.execute("SELECT id,status FROM tasks").fetchall():
            if row["status"] == "deploying" and self.reconcile(self.get(row["id"])):
                continue
            if row["status"] not in TERMINAL | WAITING | {"queued"}:
                self.update(row["id"], status="needs_attention", error="INTERRUPTED")

    def reconcile(self, task, acknowledgement=None):
        """Use the same evidence after a restart and on the live success path."""
        from .deployer import Refused, verify_receipt

        try:
            record = verify_receipt(self.root, task)
        except (Refused, OSError, KeyError, IndexError, ValueError, TypeError):
            return False
        if acknowledgement is not None and acknowledgement != record:
            return False
        details = {"deployment": record}
        if acknowledgement is None:
            details["reconciled"] = True
        if record["status"] == "rolled_back":
            code = "HEALTH_CHECK_FAILED"
            self.update(
                task["id"],
                status="failed",
                expected="deploying",
                failedStep="deploying",
                error=code,
                event={"type": "RUN_ERROR", "message": code, "code": code},
                **details,
            )
        else:
            self.update(
                task["id"],
                status="succeeded",
                expected="deploying",
                releaseId=record["releaseId"],
                previous=record["previous"],
                event={"type": "RUN_FINISHED", "runId": task["runId"], "threadId": task["id"]},
                **details,
            )
        return True
