"""Transactional v1 -> v2 migration and versioned project registry."""

import json
import os
import sqlite3
from contextlib import closing
from uuid import uuid4

SCHEMA = """
BEGIN IMMEDIATE;
ALTER TABLE events RENAME TO legacy_events;
ALTER TABLE tasks RENAME TO legacy_tasks;
DROP INDEX IF EXISTS task_queue;
DROP INDEX IF EXISTS task_project;
DROP INDEX IF EXISTS project_events;
CREATE TABLE server_meta(id TEXT PRIMARY KEY);
CREATE TABLE projects(
    id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
    description TEXT NOT NULL, version INTEGER NOT NULL, archived INTEGER NOT NULL,
    legacy_key TEXT UNIQUE
);
CREATE TABLE project_members(
    project_id TEXT NOT NULL REFERENCES projects(id), actor TEXT NOT NULL,
    access TEXT NOT NULL, PRIMARY KEY(project_id,actor)
);
CREATE TABLE team_templates(
    id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, version INTEGER NOT NULL
);
CREATE TABLE template_versions(
    template_id TEXT NOT NULL REFERENCES team_templates(id), version INTEGER NOT NULL,
    definition TEXT NOT NULL, PRIMARY KEY(template_id,version)
);
CREATE TABLE teams(
    id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id),
    name TEXT NOT NULL COLLATE NOCASE, template_id TEXT, template_version INTEGER,
    enabled INTEGER NOT NULL, version INTEGER NOT NULL, legacy INTEGER NOT NULL DEFAULT 0,
    definition TEXT NOT NULL,
    UNIQUE(project_id,id), UNIQUE(project_id,name),
    FOREIGN KEY(template_id, template_version) REFERENCES template_versions(template_id,version)
);
CREATE UNIQUE INDEX legacy_team ON teams(project_id) WHERE legacy=1;
CREATE TABLE assets(
    id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
    kind TEXT NOT NULL, adapter TEXT NOT NULL, reference TEXT NOT NULL, content TEXT NOT NULL,
    enabled INTEGER NOT NULL, version INTEGER NOT NULL
);
CREATE TABLE project_assets(
    id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id),
    asset_id TEXT NOT NULL REFERENCES assets(id), scope TEXT NOT NULL,
    actions TEXT NOT NULL, approvals TEXT NOT NULL, version INTEGER NOT NULL,
    active INTEGER NOT NULL DEFAULT 1, UNIQUE(project_id,id)
);
CREATE UNIQUE INDEX asset_scope ON project_assets(project_id,asset_id,scope) WHERE active=1;
CREATE TABLE asset_grants(
    project_id TEXT NOT NULL, binding_id TEXT NOT NULL, team_id TEXT NOT NULL,
    policy TEXT NOT NULL, version INTEGER NOT NULL,
    FOREIGN KEY(project_id,binding_id) REFERENCES project_assets(project_id,id),
    FOREIGN KEY(project_id,team_id) REFERENCES teams(project_id,id),
    PRIMARY KEY(binding_id,team_id)
);
CREATE TABLE tasks(
    ordinal INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE,
    owner TEXT NOT NULL, request_key TEXT NOT NULL, project TEXT NOT NULL,
    project_id TEXT NOT NULL, team_id TEXT NOT NULL, legacy INTEGER NOT NULL,
    status TEXT NOT NULL, snapshot TEXT NOT NULL,
    FOREIGN KEY(project_id,team_id) REFERENCES teams(project_id,id),
    UNIQUE(owner,project_id,team_id,request_key), UNIQUE(project_id,team_id,id)
);
CREATE INDEX task_queue ON tasks(status,ordinal);
CREATE INDEX task_project ON tasks(project_id,ordinal);
CREATE INDEX task_legacy ON tasks(legacy,project,ordinal);
CREATE TABLE events(
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    task TEXT REFERENCES tasks(id), seq INTEGER, project TEXT NOT NULL,
    project_id TEXT REFERENCES projects(id), team_id TEXT, legacy INTEGER NOT NULL,
    body TEXT NOT NULL, UNIQUE(task,seq),
    CHECK((task IS NULL AND seq IS NULL) OR (task IS NOT NULL AND seq IS NOT NULL)),
    FOREIGN KEY(project_id,team_id,task) REFERENCES tasks(project_id,team_id,id)
);
CREATE INDEX project_events ON events(project_id,id);
CREATE INDEX legacy_events_stream ON events(legacy,project,id);
CREATE TABLE task_assets(
    project_id TEXT NOT NULL, team_id TEXT NOT NULL, task_id TEXT NOT NULL, binding_id TEXT NOT NULL,
    FOREIGN KEY(project_id,team_id,task_id) REFERENCES tasks(project_id,team_id,id),
    FOREIGN KEY(project_id,binding_id) REFERENCES project_assets(project_id,id),
    PRIMARY KEY(task_id,binding_id)
);
CREATE INDEX affected_tasks ON task_assets(binding_id,team_id);
CREATE TABLE operation_requests(
    id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id), binding_id TEXT NOT NULL,
    action TEXT NOT NULL, state TEXT NOT NULL, descriptor TEXT NOT NULL,
    FOREIGN KEY(task_id,binding_id) REFERENCES task_assets(task_id,binding_id),
    UNIQUE(task_id,binding_id,action)
);
CREATE TABLE audit_log(
    id INTEGER PRIMARY KEY, time TEXT NOT NULL, actor TEXT NOT NULL,
    project_id TEXT REFERENCES projects(id), action TEXT NOT NULL, details TEXT NOT NULL
);
CREATE INDEX project_audit ON audit_log(project_id,id);
CREATE TABLE knowledge_entries(
    id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id), team_id TEXT,
    title TEXT NOT NULL, content TEXT NOT NULL, sources TEXT NOT NULL, version INTEGER NOT NULL,
    FOREIGN KEY(project_id,team_id) REFERENCES teams(project_id,id)
);
CREATE TABLE channel_bindings(
    chat INTEGER NOT NULL, topic INTEGER NOT NULL, project_id TEXT NOT NULL, team_id TEXT NOT NULL,
    users TEXT NOT NULL, approvers TEXT NOT NULL, version INTEGER NOT NULL,
    FOREIGN KEY(project_id,team_id) REFERENCES teams(project_id,id), PRIMARY KEY(chat,topic)
);
"""

TEMPLATES = [
    (
        "全栈开发",
        "plan",
        [
            ("项目经理", "拆分需求和验收标准"),
            ("开发工程师", "给出实现步骤"),
            ("代码审核员", "独立审核交付结果"),
        ],
    ),
    (
        "内容运营",
        "plan",
        [
            ("运营负责人", "确认受众和目标"),
            ("内容编辑", "根据获准的素材撰写文案"),
            ("数据分析师", "核对指标和结论"),
        ],
    ),
    (
        "系统运维",
        "plan",
        [("运维工程师", "整理操作步骤与回退方案"), ("审计员", "复核影响范围和权限")],
    ),
    ("数据分析", "plan", [("分析师", "检查报表和提取指标"), ("复核员", "核对口径和数据来源")]),
    (
        "本地版本演练",
        "rehearsal",
        [("开发工程师", "构建本地版本示例"), ("代码审核员", "独立复核演练候选版本")],
    ),
]


def uid():
    return uuid4().hex


def definition(workflow, roles):
    return {
        "workflow": workflow,
        "model": "server",
        "roles": [
            {
                "id": uid(),
                "name": name,
                "instructions": goal,
                "tools": ["read", "write"]
                if (i == 0 and name != "项目经理") or "开发工程师" == name
                else ["read"],
            }
            for i, (name, goal) in enumerate(roles)
        ],
    }


def create_legacy(db, key, workflow, archived=False):
    pid, tid = uid(), uid()
    db.execute("INSERT INTO projects VALUES(?,?,?,1,?,?)", (pid, key, "", archived, key))
    db.execute("INSERT INTO project_members VALUES(?,?,?)", (pid, "mac", "owner"))
    doc = definition(workflow, [("项目经理", "保留原有服务端工作流")])
    db.execute(
        "INSERT INTO teams(id,project_id,name,enabled,version,legacy,definition) VALUES(?,?,?,1,1,1,?)",
        (tid, pid, "默认团队", json.dumps(doc, ensure_ascii=False)),
    )
    return pid, tid


def migrate(db, path, project, workflow, backup):
    # A cold backup of the committed v1 state stays next to the source. A failed
    # migration never overwrites an earlier backup or advances user_version.
    if backup:
        target = path.with_name(f"{path.name}.v1-{uid()}.bak")
        os.close(os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
        with closing(sqlite3.connect(target)) as copy:
            db.backup(copy)
            if copy.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                raise RuntimeError("Legacy backup verification failed")
    with db:
        db.executescript(SCHEMA)
        db.execute("INSERT INTO server_meta VALUES(?)", (uid(),))
        for name, mode, roles in TEMPLATES:
            template = uid()
            db.execute("INSERT INTO team_templates VALUES(?,?,1)", (template, name))
            db.execute(
                "INSERT INTO template_versions VALUES(?,1,?)",
                (template, json.dumps(definition(mode, roles), ensure_ascii=False)),
            )
        keys = {r[0] for r in db.execute("SELECT DISTINCT project FROM legacy_tasks")}
        # Only configured v1 deployments and imported history need a legacy team.
        # The built-in demo is provisioned through the regular project registry.
        if project != "demo":
            keys.add(project)
        for key in sorted(keys):
            pid, tid = create_legacy(db, key, workflow, archived=key != project)
            db.execute(
                """
                INSERT INTO tasks
                SELECT ordinal,id,owner,request_key,project,?,?,1,status,
                    json_set(snapshot,'$.projectId',?,'$.teamId',?,'$.legacy',json('true'))
                FROM legacy_tasks WHERE project=?
                """,
                (pid, tid, pid, tid, key),
            )
        db.execute("""
            INSERT INTO events
            SELECT e.id,e.task,e.seq,e.project,t.project_id,t.team_id,1,e.body
              FROM legacy_events e JOIN tasks t ON t.id=e.task AND t.project=e.project
              ORDER BY e.id
            """)
        for table in ("tasks", "events"):
            if db.execute(
                f"SELECT (SELECT count(*) FROM {table}) != (SELECT count(*) FROM legacy_{table})"
            ).fetchone()[0]:
                raise RuntimeError("Incomplete project migration")
        if (
            db.execute("""
            SELECT 1 FROM tasks AS t WHERE
                json_extract(t.snapshot, '$.id') IS NOT t.id OR
                json_extract(t.snapshot, '$.project') IS NOT t.project OR
                json_extract(t.snapshot, '$.owner') IS NOT t.owner OR
                json_extract(t.snapshot, '$.status') IS NOT t.status OR
                json_extract(t.snapshot, '$.seq') IS NOT (SELECT MAX(seq) FROM events e WHERE e.task=t.id)
            LIMIT 1""").fetchone()
            or db.execute("""
            SELECT 1 FROM events WHERE
                json_extract(body,'$.seq') IS NOT seq OR
                coalesce(json_extract(body,'$.taskId'),task) != task OR
                coalesce(json_extract(body,'$.project'),project) != project LIMIT 1
        """).fetchone()
        ):
            raise RuntimeError("Incomplete task or event identity in project migration")
        db.execute("DROP TABLE legacy_events")
        db.execute("DROP TABLE legacy_tasks")
        if db.execute("PRAGMA foreign_key_check").fetchone():
            raise RuntimeError("Invalid project references")
        db.execute("PRAGMA user_version=2")
