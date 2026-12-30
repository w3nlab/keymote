"""One SQLite writer, one process. No await inside a state transition."""

import asyncio
import json
import sqlite3
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

from .schema import migrate

TERMINAL = {"succeeded", "failed", "cancelled", "rejected", "revoked", "expired", "needs_attention"}
WAITING = {"awaiting_approval", "awaiting_device"}


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def encode(data):
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"))


class Conflict(Exception):
    pass


class Store:
    def __init__(self, path: Path, project="demo", workflow="plan"):
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.root = path.parent
        self.db = sqlite3.connect(path)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA foreign_keys=ON")
        version = self.db.execute("PRAGMA user_version").fetchone()[0]
        if version > 2:
            self.db.close()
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
        if version < 2:
            try:
                migrate(self.db, path, project, workflow, backup=version == 1)
            except BaseException:
                self.db.close()
                raise
        self.server_id = self.db.execute("SELECT id FROM server_meta").fetchone()[0]
        self.changed = asyncio.Event()

    @contextmanager
    def atomic(self):
        """Nested writes share the outer transaction. Never await inside."""
        if self.db.in_transaction:
            yield
            return
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            yield

    def legacy(self, project):
        row = self.db.execute(
            """
            SELECT p.id, t.id AS team FROM projects p JOIN teams t ON p.id=t.project_id
            WHERE p.legacy_key=? AND t.legacy=1 AND p.archived=0 AND t.enabled=1
            """,
            (project,),
        ).fetchone()
        return (row["id"], row["team"]) if row else None

    def wake(self):
        self.changed.set()
        self.changed = asyncio.Event()

    def cursor(self):
        return self.db.execute("SELECT coalesce(max(id),0) FROM events").fetchone()[0]

    def notify(self, project_id, name="registry.changed"):
        body = {"version": 2, "time": now(), "event": {"type": "CUSTOM", "name": name}}
        self.db.execute(
            "INSERT INTO events(project,project_id,legacy,body) VALUES(?,?,0,?)",
            (project_id or "", project_id, encode(body)),
        )
        self.wake()

    def audit(self, actor, project_id, action, **details):
        self.db.execute(
            "INSERT INTO audit_log(time,actor,project_id,action,details) VALUES(?,?,?,?,?)",
            (now(), actor, project_id, action, encode(details)),
        )

    def get(self, task_id):
        row = self.db.execute("SELECT snapshot FROM tasks WHERE id=?", (task_id,)).fetchone()
        return json.loads(row[0]) if row else None

    def list_tasks(
        self,
        project,
        before=None,
        limit=50,
        status=None,
        prefix=None,
        *,
        v2=False,
        team=None,
        origin=None,
    ):
        scope = "project_id=?" if v2 else "legacy=1 AND project=?"
        where, extra = "", ()
        if status == "active":
            extra = tuple(sorted(TERMINAL))
            where = " AND status NOT IN (" + ",".join("?" for _ in extra) + ")"
        elif status:
            where, extra = " AND status=?", (status,)
        if prefix:
            where += " AND id>=? AND id<?"
            extra += (prefix, prefix + "g")
        if team:
            where += " AND team_id=?"
            extra += (team,)
        if origin:
            where += " AND (json_extract(snapshot,'$.telegram') IS NULL OR (json_extract(snapshot,'$.telegram.chat')=? AND coalesce(json_extract(snapshot,'$.telegram.topic'),0)=?))"
            where += " AND json_extract(snapshot, '$.channelCursor') >= ?"
            extra += tuple(origin)
        rows = self.db.execute(
            f"SELECT ordinal, snapshot FROM tasks WHERE {scope} AND ordinal<?"
            + where
            + " ORDER BY ordinal DESC LIMIT ?",
            (project, before or 2**63 - 1, *extra, limit + 1),
        ).fetchall()
        cursor = self.cursor()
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
        context=None,
    ):
        with self.atomic():
            ids = (context["projectId"], context["teamId"]) if context else self.legacy(project)
            if not ids:
                raise Conflict("No active legacy team")
            pid, tid = ids
            row = self.db.execute(
                "SELECT snapshot FROM tasks WHERE owner=? AND project_id=? AND team_id=? AND request_key=?",
                (owner, pid, tid, key),
            ).fetchone()
            inputs = dict(
                project=project, prompt=prompt, source=source, mode=mode, presentOnMac=present
            )
            if origin:
                inputs["telegram"] = origin
            if context:
                inputs["assets"] = context["assets"]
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
                projectId=pid,
                teamId=tid,
                legacy=context is None,
                **inputs,
            )
            if context:
                task.update(context)
            self.db.execute(
                "INSERT INTO tasks(id,owner,request_key,project,project_id,team_id,legacy,status,snapshot) VALUES(?,?,?,?,?,?,?,?,?)",
                (task["id"], owner, key, project, pid, tid, context is None, task["status"], "{}"),
            )
            for item in task.get("assets", []):
                self.db.execute(
                    "INSERT INTO task_assets VALUES(?,?,?,?)",
                    (pid, tid, task["id"], item["bindingId"]),
                )
            for op in task.get("operations", []):
                self.db.execute(
                    "INSERT INTO operation_requests VALUES(?,?,?,?,?,?)",
                    (op["id"], task["id"], op["bindingId"], op["action"], op["state"], encode(op)),
                )
            self._append(task, {"type": "CUSTOM", "name": "task.status", "value": task["status"]})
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
        if not task.get("legacy", True):
            body.update(version=2, projectId=task["projectId"], teamId=task["teamId"])
        self.db.execute(
            "UPDATE tasks SET status=?, snapshot=? WHERE id=?",
            (task["status"], encode(task), task["id"]),
        )
        self.db.execute(
            "INSERT INTO events(task,seq,project,project_id,team_id,legacy,body) VALUES(?,?,?,?,?,?,?)",
            (
                task["id"],
                task["seq"],
                task["project"],
                task["projectId"],
                task["teamId"],
                task["legacy"],
                encode(body),
            ),
        )
        self.wake()

    def update(self, task_id, *, status=None, event=None, expected=None, **changes):
        with self.atomic():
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
            if task.get("operations") and (status in TERMINAL or "operations" in changes):
                for op in task["operations"]:
                    if status in TERMINAL and op["state"] in {"pending", "approved", "ready"}:
                        op["state"] = "expired" if status == "expired" else "revoked"
                    self.db.execute(
                        "UPDATE operation_requests SET state=?,descriptor=? WHERE task_id=? AND id=?",
                        (op["state"], encode(op), task_id, op["id"]),
                    )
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
                "SELECT id,body FROM events WHERE legacy=1 AND project=? AND task=? AND seq>? ORDER BY seq LIMIT ?",
                (project, task_id, after, limit),
            )
        else:
            rows = self.db.execute(
                "SELECT id,body FROM events WHERE legacy=1 AND project=? AND id>? ORDER BY id LIMIT ?",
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

    def metrics(self, project, after, *, v2=False):
        """Small project-level aggregates only. Missing measurements stay null."""
        scope = "project_id=?" if v2 else "legacy=1 AND project=?"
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
            FROM tasks WHERE """
            + scope,
            (project,),
        ).fetchone()
        usage = self.db.execute(
            """SELECT count(*) AS cliCalls,
                    sum(json_extract(call.value,'$.tokens.input_tokens')) AS knownCLIInputTokens,
                    sum(json_extract(call.value,'$.tokens.output_tokens')) AS knownCLIOutputTokens,
                    count(*) FILTER (WHERE json_extract(call.value,'$.tokens.input_tokens') IS NULL
                      OR json_extract(call.value,'$.tokens.output_tokens') IS NULL) AS unmeteredCalls
               FROM tasks, json_each(tasks.snapshot,'$.sessions') AS call WHERE """
            + scope,
            (project,),
        ).fetchone()
        count = None
        if after is not None:
            count = self.db.execute(
                f"SELECT count(*) FROM events WHERE {scope} AND id>?", (project, after)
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
