"""Project, template, permission and context registry. All mutations are synchronous."""

import json

from .assets import (
    SENSITIVE,
    available,
    denied,
    effective,
    hidden,
    invalid,
    normalize_grant,
    public_asset,
    restrict_roles,
    validate_asset,
    validate_binding,
)
from .schema import uid
from .store import TERMINAL, Conflict, encode


def check_version(expected, row):
    if expected != row["version"]:
        raise Conflict(f"Stale version. Current version is {row['version']}")


def checked_roles(roles, existing=()):
    used = set()
    names = set()
    current = {r["id"] for r in existing}
    for role in roles:
        if role.get("id") and (role["id"] not in current or role["id"] in used):
            invalid()
        if role["name"].casefold() in names:
            invalid()
        names.add(role["name"].casefold())
        role["id"] = role.get("id") or uid()
        used.add(role["id"])
    return roles


def instantiate_definition(template, prior=None):
    """Track template lineage separately from editable, instance-local role IDs."""
    mapping = prior or {}
    doc = {k: template[k] for k in ("model", "workflow")}
    roles = []
    sources = {}
    for original in template["roles"]:
        key = original["id"]
        local = mapping.get(key) or uid()
        sources[key] = local
        roles.append(original | {"id": local})
    return doc | {"roles": roles, "roleSources": sources}


class Registry:
    def __init__(self, store, config):
        self.store = store
        self.config = config
        self.db = store.db
        self.cancel_running = None

    def one(self, sql, *args):
        row = self.db.execute(sql, args).fetchone()
        if not row:
            hidden()
        return dict(row)

    def project(self, pid, *, active=False):
        row = self.one("SELECT * FROM projects WHERE id=?", pid)
        if active and row["archived"]:
            raise Conflict("Project archived")
        return row

    def team(self, pid, tid, *, active=False):
        t = self.one("SELECT * FROM teams WHERE project_id=? AND id=?", pid, tid)
        if active and not t["enabled"]:
            denied()
        return self.team_view(t)

    @staticmethod
    def team_view(t):
        definition = json.loads(t["definition"])
        definition.pop("roleSources", None)
        return dict(
            id=t["id"],
            projectId=t["project_id"],
            name=t["name"],
            templateId=t["template_id"],
            templateVersion=t["template_version"],
            enabled=bool(t["enabled"]),
            version=t["version"],
            legacy=bool(t["legacy"]),
            **definition,
        )

    def teams(self, pid):
        return [
            self.team_view(t)
            for t in self.db.execute(
                "SELECT * FROM teams WHERE project_id=? ORDER BY rowid", (pid,)
            )
        ]

    def template(self, key, version=None):
        row = self.one("SELECT * FROM team_templates WHERE id=?", key)
        rev = version or row["version"]
        doc = self.one(
            "SELECT definition FROM template_versions WHERE template_id=? AND version=?", key, rev
        )
        return {"id": key, "name": row["name"], "version": rev, **json.loads(doc["definition"])}

    def templates(self):
        return [
            self.template(r["id"])
            for r in self.db.execute("SELECT id FROM team_templates ORDER BY rowid")
        ]

    def save_template(self, body, key=None):
        doc = body.model_dump(include={"roles", "workflow", "model"})
        with self.store.atomic():
            if key:
                old = self.template(key)
                check_version(body.expectedVersion, old)
                rev = old["version"] + 1
                self.db.execute("UPDATE team_templates SET version=? WHERE id=?", (rev, key))
            else:
                key = uid()
                rev = 1
                self.db.execute("INSERT INTO team_templates VALUES(?,?,?)", (key, body.name, rev))
            checked_roles(doc["roles"], old["roles"] if rev > 1 else ())
            self.db.execute("INSERT INTO template_versions VALUES(?,?,?)", (key, rev, encode(doc)))
            self.store.audit("mac", None, "template.published", templateId=key, version=rev)
            self.store.notify(None)
        return self.template(key)

    def summary(self, pid):
        p = self.project(pid)
        terminal = tuple(sorted(TERMINAL))
        stats = self.one(
            """SELECT COUNT(*) AS total, count(*) FILTER(WHERE status='awaiting_approval') AS pending,
            count(*) FILTER(WHERE status NOT IN ("""
            + ",".join("?" for _ in terminal)
            + """)) AS active
            FROM tasks WHERE project_id=?""",
            *terminal,
            pid,
        )
        return {
            "id": pid,
            "name": p["name"],
            "description": p["description"],
            "version": p["version"],
            "archived": bool(p["archived"]),
            "legacy": p["legacy_key"] == self.config.project,
            "teams": self.teams(pid),
            **stats,
        }

    def bootstrap(self):
        return {
            "version": 2,
            "serverId": self.store.server_id,
            "deviceTasks": [
                {"projectId": t["projectId"], "taskId": t["id"]}
                for t in self.store.pending("awaiting_device")
            ],
            "cursor": self.store.cursor(),
            "projects": [
                self.summary(r["id"])
                for r in self.db.execute(
                    "SELECT p.id FROM projects p JOIN project_members m ON p.id=m.project_id WHERE m.actor='mac' ORDER BY p.rowid"
                )
            ],
        }

    def changed(self, pid, action, **details):
        self.db.execute("UPDATE projects SET version=version+1 WHERE id=?", (pid,))
        self.store.audit("mac", pid, action, **details)
        self.store.notify(
            pid,
            "access.changed"
            if action
            in {
                "grants.changed",
                "asset.updated",
                "binding.updated",
                "team.updated",
                "project.archived",
                "knowledge.deleted",
                "channel.updated",
            }
            else "registry.changed",
        )

    def create_project(self, body):
        pid = uid()
        with self.store.atomic():
            self.db.execute(
                "INSERT INTO projects VALUES(?,?,?,1,0,NULL)", (pid, body.name, body.description)
            )
            self.db.execute("INSERT INTO project_members VALUES(?,'mac','owner')", (pid,))
            self.store.audit("mac", pid, "project.created")
            self.store.notify(pid)
        return self.summary(pid)

    def edit_project(self, pid, body):
        with self.store.atomic():
            p = self.project(pid)
            check_version(body.expectedVersion, p)
            if p["archived"] and body.archived is not False:
                raise Conflict("Restore the project first")
            if body.archived and self.summary(pid)["active"]:
                raise Conflict("Resolve active tasks before archiving")
            if (
                p["legacy_key"]
                and p["legacy_key"] != self.config.project
                and body.archived is False
            ):
                raise Conflict("Legacy configuration mismatch")
            self.db.execute(
                """UPDATE projects SET name=coalesce(?,name),description=coalesce(?,description),
                              archived=coalesce(?,archived) WHERE id=?""",
                (body.name, body.description, body.archived, pid),
            )
            self.changed(pid, "project.archived" if body.archived else "project.updated")
        return self.summary(pid)

    def instantiate(self, pid, body, *, model=None):
        self.project(pid, active=True)
        source = self.template(body.templateId, body.templateVersion)
        tid = uid()
        doc = instantiate_definition(source)
        if model is not None:
            doc["model"] = model
        with self.store.atomic():
            self.db.execute(
                """INSERT INTO teams(id,project_id,name,template_id,template_version,enabled,version,definition)
                          VALUES(?,?,?,?,?,1,1,?)""",
                (tid, pid, body.name, source["id"], source["version"], encode(doc)),
            )
            self.changed(
                pid, "team.created", teamId=tid, templateId=source["id"], version=source["version"]
            )
        return self.team(pid, tid)

    def edit_team(self, pid, tid, body, preview=False):
        self.project(pid, active=True)
        team = self.team(pid, tid)
        if team["legacy"]:
            denied()
        check_version(body.expectedVersion, team)
        doc = json.loads(self.one("SELECT definition FROM teams WHERE id=?", tid)["definition"])
        version = team["templateVersion"]
        if body.templateVersion is not None:
            if body.roles is not None or body.workflow or body.model:
                invalid()
            version = body.templateVersion
            template = self.template(team["templateId"], version)
            doc = instantiate_definition(template, doc.get("roleSources"))
        if body.roles:
            doc["roles"] = checked_roles([r.model_dump() for r in body.roles], team["roles"])
            known = {r["id"] for r in doc["roles"]}
            doc["roleSources"] = {k: v for k, v in doc.get("roleSources", {}).items() if v in known}
        if body.workflow:
            doc["workflow"] = body.workflow
        if body.model:
            doc["model"] = body.model
        removed = {r["id"] for r in team["roles"]} - {r["id"] for r in doc["roles"]}
        restricted = any(
            set(a["tools"]) - set(b["tools"])
            for a in team["roles"]
            for b in doc["roles"]
            if a["id"] == b["id"]
        )
        reset = bool(removed or restricted or body.enabled is False)
        impact = self.affected(pid, team_id=tid) if reset else []
        if preview:
            after = (
                team
                | {k: doc[k] for k in ("model", "workflow", "roles")}
                | body.model_dump(exclude_none=True, exclude={"roles", "expectedVersion"})
            )
            return {
                "before": team,
                "after": after,
                "accessChanges": self.access_changes(pid, team=after),
                "affected": impact,
            }
        with self.store.atomic():
            self.db.execute(
                """UPDATE teams SET version=version+1, name=coalesce(?,name),enabled=coalesce(?,enabled),
                           template_version=?,definition=? WHERE project_id=? AND id=?""",
                (body.name, body.enabled, version, encode(doc), pid, tid),
            )
            if reset:
                for row in self.db.execute(
                    "SELECT binding_id,policy FROM asset_grants WHERE team_id=?", (tid,)
                ).fetchall():
                    policy = json.loads(row["policy"])
                    restrict_roles(policy, doc["roles"])
                    if body.enabled is False:
                        policy.update(roles=[], allow=[], approval=[])
                    self.db.execute(
                        "UPDATE asset_grants SET version=version+1,policy=? WHERE binding_id=? AND team_id=?",
                        (encode(policy), row["binding_id"], tid),
                    )
            self.revoke(impact)
            self.changed(pid, "team.updated", teamId=tid, version=team["version"] + 1)
        self.interrupt(impact)
        return self.team(pid, tid)

    def access_changes(self, pid, *, team=None, binding=None, policy=None, clear=False):
        """Compare the effective role rights with the proposed edit, including idle teams."""
        changes = []
        team_id = team["id"] if team else None
        binding_id = binding["id"] if binding else None
        rows = self.db.execute(
            """SELECT team_id,binding_id,policy FROM asset_grants WHERE project_id=?
               AND (? IS NULL OR team_id=?) AND (? IS NULL OR binding_id=?) ORDER BY rowid""",
            (pid, team_id, team_id, binding_id, binding_id),
        ).fetchall()
        pairs = {(r["team_id"], r["binding_id"]): json.loads(r["policy"]) for r in rows}
        if policy:
            pairs.setdefault((policy["teamId"], policy["bindingId"]), None)
        for (tid, bid), before in pairs.items():
            original = self.team(pid, tid)
            asset = self.binding(pid, bid)
            after = None if clear else policy or before
            prior = effective(original, asset, before) if asset["available"] else []
            proposed = (
                effective(team or original, binding or asset, after) if asset["available"] else []
            )
            if prior != proposed:
                changes.append(
                    {
                        "projectId": pid,
                        "teamId": tid,
                        "bindingId": bid,
                        "asset": asset["name"],
                        "scope": asset["scope"],
                        "before": prior,
                        "after": proposed,
                    }
                )
        return changes

    def affected(self, pid, *, team_id=None, binding_id=None, channel=None):
        sql = "SELECT id,team_id,status FROM tasks t WHERE project_id=? AND legacy=0"
        args = [pid]
        if team_id:
            sql += " AND (team_id=? OR json_extract(snapshot,'$.handoffTeamId')=?)"
            args.extend((team_id, team_id))
        if binding_id:
            sql += (
                " AND EXISTS(SELECT 1 FROM task_assets a WHERE a.task_id=t.id AND a.binding_id=?)"
            )
            args.append(binding_id)
        if channel:
            sql += """ AND ((json_extract(snapshot,'$.telegram.chat')=? AND json_extract(snapshot,'$.telegram.topic')=?)
                       OR (json_extract(snapshot,'$.approvalChannel.chat')=? AND json_extract(snapshot,'$.approvalChannel.topic')=?))"""
            args.extend((*channel, *channel))
        return [
            {"taskId": r["id"], "projectId": pid, "teamId": r["team_id"], "status": r["status"]}
            for r in self.db.execute(sql, args)
            if r["status"] not in TERMINAL
        ]

    def revoke(self, impact):
        for target in impact:
            # In-flight external work may have side effects. Never report it as undone.
            status = "needs_attention" if target["status"] == "deploying" else "revoked"
            self.store.update(
                target["taskId"], status=status, error="ACCESS_REVOKED", restricted=True
            )
            self.store.audit(
                "mac",
                target["projectId"],
                "task.revoked",
                **{k: v for k, v in target.items() if k != "projectId"},
            )

    def interrupt(self, impact):
        if self.cancel_running:
            for target in impact:
                self.cancel_running(target["taskId"])

    def asset(self, aid):
        return self.one("SELECT * FROM assets WHERE id=?", aid)

    def assets(self):
        return [
            public_asset(self.config, r)
            for r in self.db.execute("SELECT * FROM assets ORDER BY rowid")
        ]

    def add_asset(self, body):
        validate_asset(body.kind, body.adapter, body.reference, body.content)
        aid = uid()
        with self.store.atomic():
            self.db.execute(
                "INSERT INTO assets VALUES(?,?,?,?,?,?,1,1)",
                (aid, body.name, body.kind, body.adapter, body.reference, body.content),
            )
            self.store.audit("mac", None, "asset.created", assetId=aid, kind=body.kind)
            self.store.notify(None)
        return public_asset(self.config, self.asset(aid))

    def edit_asset(self, aid, body, preview=False):
        old = self.asset(aid)
        check_version(body.expectedVersion, old)
        asset = old | body.model_dump(exclude_none=True)
        validate_asset(asset["kind"], asset["adapter"], asset["reference"], asset["content"])
        bindings = self.db.execute(
            "SELECT * FROM project_assets WHERE asset_id=? AND active=1", (aid,)
        ).fetchall()
        impact = {
            t["taskId"]: t
            for b in bindings
            for t in self.affected(b["project_id"], binding_id=b["id"])
        }
        clear = (
            not asset["enabled"]
            or old["reference"] != asset["reference"]
            or old["content"] != asset["content"]
        )
        if preview:
            return {
                "affected": list(impact.values()),
                "projects": sorted({b["project_id"] for b in bindings}),
                "accessChanges": [
                    change
                    for b in bindings
                    if clear
                    for change in self.access_changes(
                        b["project_id"], binding=self.binding(b["project_id"], b["id"]), clear=True
                    )
                ],
            }
        with self.store.atomic():
            self.db.execute(
                "UPDATE assets SET name=?,enabled=?,reference=?,content=?,version=version+1 WHERE id=?",
                (asset["name"], asset["enabled"], asset["reference"], asset["content"], aid),
            )
            if clear:
                self.db.execute(
                    "DELETE FROM asset_grants WHERE binding_id IN (SELECT id FROM project_assets WHERE asset_id=?)",
                    (aid,),
                )
            self.revoke(impact.values())
            for pid in {b["project_id"] for b in bindings}:
                self.changed(pid, "asset.updated", assetId=aid)
            self.store.audit("mac", None, "asset.updated", assetId=aid, version=old["version"] + 1)
            self.store.notify(None, "access.changed")
        self.interrupt(impact.values())
        return public_asset(self.config, self.asset(aid))

    def binding(self, pid, bid):
        row = self.one(
            "SELECT * FROM project_assets WHERE project_id=? AND id=? AND active=1", pid, bid
        )
        a = self.asset(row["asset_id"])
        return {
            "id": bid,
            "projectId": pid,
            "assetId": a["id"],
            "kind": a["kind"],
            "name": a["name"],
            "adapter": a["adapter"],
            "active": bool(row["active"]),
            "scope": row["scope"],
            "allowedActions": json.loads(row["actions"]),
            "approvalActions": json.loads(row["approvals"]),
            "assetVersion": a["version"],
            "version": row["version"],
            "enabled": bool(a["enabled"]),
            "available": available(self.config, a),
        }

    def grant(self, bid, tid):
        row = self.db.execute(
            "SELECT * FROM asset_grants WHERE binding_id=? AND team_id=?", (bid, tid)
        ).fetchone()
        return (json.loads(row["policy"]) | {"version": row["version"]}) if row else None

    def bindings(self, pid):
        self.project(pid)
        return [
            self.binding(pid, r["id"])
            for r in self.db.execute(
                "SELECT id FROM project_assets WHERE project_id=? AND active=1 ORDER BY rowid",
                (pid,),
            )
        ]

    def grants(self, pid):
        return [
            json.loads(r["policy"]) | {"version": r["version"]}
            for r in self.db.execute(
                "SELECT policy,version FROM asset_grants WHERE project_id=?", (pid,)
            )
        ]

    def bind(self, pid, body):
        self.project(pid, active=True)
        a = self.asset(body.assetId)
        if not a["enabled"]:
            denied()
        validate_binding(a, body.scope, body.allowedActions, body.approvalActions)
        bid = uid()
        approvals = sorted(set(body.approvalActions) | (set(body.allowedActions) & SENSITIVE))
        with self.store.atomic():
            self.db.execute(
                "INSERT INTO project_assets VALUES(?,?,?,?,?,?,1,1)",
                (
                    bid,
                    pid,
                    body.assetId,
                    body.scope,
                    encode(body.allowedActions),
                    encode(approvals),
                ),
            )
            self.changed(pid, "binding.created", bindingId=bid, assetId=body.assetId)
        return self.binding(pid, bid)

    def edit_binding(self, pid, bid, body, preview=False):
        self.project(pid, active=True)
        old = self.binding(pid, bid)
        check_version(body.expectedVersion, old)
        binding = old | body.model_dump(exclude_none=True)
        actions = binding["allowedActions"]
        approvals = sorted(set(binding["approvalActions"]) | (set(actions) & SENSITIVE))
        validate_binding(binding, binding["scope"], actions, approvals)
        binding["approvalActions"] = approvals
        clear = binding["scope"] != old["scope"] or not binding["active"]
        impact = self.affected(pid, binding_id=bid)
        if preview:
            return {
                "affected": impact,
                "before": old,
                "after": binding,
                "accessChanges": self.access_changes(pid, binding=binding, clear=clear),
            }
        with self.store.atomic():
            self.db.execute(
                """UPDATE project_assets SET scope=?,actions=?,approvals=?,version=version+1,active=? WHERE id=?""",
                (binding["scope"], encode(actions), encode(approvals), binding["active"], bid),
            )
            if clear:
                self.db.execute("DELETE FROM asset_grants WHERE binding_id=?", (bid,))
            else:
                # Removing a permission at the project ceiling must not resurrect it
                # later when the ceiling is relaxed.
                for row in self.db.execute(
                    "SELECT * FROM asset_grants WHERE binding_id=?", (bid,)
                ).fetchall():
                    policy = json.loads(row["policy"])
                    for rule in [policy, *policy["roles"]]:
                        for field in ("allow", "approval"):
                            rule[field] = sorted(set(rule[field]) & set(actions))
                    self.db.execute(
                        "UPDATE asset_grants SET policy=?,version=version+1 WHERE binding_id=? AND team_id=?",
                        (encode(policy), bid, row["team_id"]),
                    )
            self.revoke(impact)
            self.changed(pid, "binding.updated", bindingId=bid, active=binding["active"])
        self.interrupt(impact)
        return self.binding(pid, bid) if binding["active"] else {"id": bid, "active": False}

    def change_grants(self, pid, body, preview):
        p = self.project(pid, active=True)
        check_version(body.expectedVersion, p)
        seen = set()
        impact = {}
        changes = []
        access = []
        for change in body.grants:
            key = (change.bindingId, change.teamId)
            if key in seen:
                invalid()
            seen.add(key)
            binding = self.binding(pid, change.bindingId)
            team = self.team(pid, change.teamId)
            old = self.grant(*key)
            policy = normalize_grant(team, binding, change)
            if old and all(old[k] == v for k, v in policy.items()):
                continue
            for t in self.affected(pid, binding_id=key[0], team_id=key[1]):
                impact[t["taskId"]] = t
            if preview:
                access.extend(self.access_changes(pid, team=team, binding=binding, policy=policy))
            changes.append(
                {
                    "before": old,
                    "after": policy,
                    "effective": effective(team, binding, policy) if binding["available"] else [],
                }
            )
        if not preview and changes:
            with self.store.atomic():
                for item in changes:
                    g = item["after"]
                    self.db.execute(
                        """INSERT INTO asset_grants VALUES(?,?,?,?,1) ON CONFLICT(binding_id,team_id)
                                     DO UPDATE SET policy=excluded.policy,version=version+1""",
                        (pid, g["bindingId"], g["teamId"], encode(g)),
                    )
                    self.store.audit(
                        "mac",
                        pid,
                        "team.grant",
                        bindingId=g["bindingId"],
                        teamId=g["teamId"],
                        allow=g["allow"],
                        deny=g["deny"],
                        approval=g["approval"],
                        version=p["version"] + 1,
                    )
                self.revoke(impact.values())
                self.changed(pid, "grants.changed", count=len(changes))
            self.interrupt(impact.values())
        return {
            "version": self.project(pid)["version"],
            "changes": changes,
            "accessChanges": access,
            "affected": list(impact.values()),
        }

    def effective_assets(self, pid, tid):
        self.project(pid, active=True)
        team = self.team(pid, tid, active=True)
        rows = []
        for b in self.bindings(pid):
            rights = effective(team, b, self.grant(b["id"], tid))
            if rights and b["available"]:
                rows.append(
                    {k: b[k] for k in ("id", "name", "kind", "adapter", "scope")}
                    | {"permissions": rights}
                )
        return rows

    def notes(self, pid, *, include_restricted=False):
        # Keep a removable placeholder for the manager. Neither the role nor the
        # manager should receive text derived from an old or disabled source.
        rows = self.db.execute(
            "SELECT * FROM knowledge_entries WHERE project_id=? ORDER BY rowid", (pid,)
        ).fetchall()
        if not rows:
            return []
        live = {
            (r["binding_id"], r["binding_version"], r["version"])
            for r in self.db.execute(
                """SELECT p.id AS binding_id,p.version AS binding_version,a.version,a.enabled,a.adapter
                   FROM project_assets p JOIN assets a ON p.asset_id=a.id
                   WHERE p.active=1 AND p.project_id=?""",
                (pid,),
            )
            if available(self.config, r)
        }
        notes = []
        for r in rows:
            sources = json.loads(r["sources"])
            restricted = any(
                (s["id"], s["version"], s["assetVersion"]) not in live for s in sources
            )
            if restricted and not include_restricted:
                continue
            notes.append(
                dict(
                    id=r["id"],
                    projectId=pid,
                    teamId=r["team_id"],
                    title="" if restricted else r["title"],
                    content="" if restricted else r["content"],
                    sources=sources,
                    restricted=restricted,
                    version=r["version"],
                )
            )
        return notes

    def add_note(self, pid, body):
        self.project(pid, active=True)
        if body.teamId:
            self.team(pid, body.teamId, active=True)
        sources = []
        for bid in set(body.sources):
            b = self.binding(pid, bid)
            if not b["available"]:
                denied()
            sources.append({"id": bid, "version": b["version"], "assetVersion": b["assetVersion"]})
        key = uid()
        with self.store.atomic():
            self.db.execute(
                "INSERT INTO knowledge_entries VALUES(?,?,?,?,?,?,1)",
                (key, pid, body.teamId, body.title, body.content, encode(sources)),
            )
            self.changed(pid, "knowledge.created", noteId=key, teamId=body.teamId)
        return {"id": key}

    def remove_note(self, pid, key):
        self.project(pid, active=True)
        note = self.one("SELECT * FROM knowledge_entries WHERE project_id=? AND id=?", pid, key)
        impact = []
        for target in self.affected(pid, team_id=note["team_id"]):
            task = self.store.get(target["taskId"])
            parent = self.store.get(task["handoff"]["taskId"]) if task.get("handoff") else None
            if key in task.get("noteIds", []) or (parent and key in parent.get("noteIds", [])):
                impact.append(target)
        with self.store.atomic():
            self.db.execute("DELETE FROM knowledge_entries WHERE id=?", (key,))
            self.revoke(impact)
            self.changed(pid, "knowledge.deleted", noteId=key)
        self.interrupt(impact)
        return {"id": key, "affected": impact}

    def channel(self, chat, topic):
        row = self.one("SELECT * FROM channel_bindings WHERE chat=? AND topic=?", chat, topic)
        return {
            "chat": chat,
            "topic": topic,
            "projectId": row["project_id"],
            "teamId": row["team_id"],
            "users": json.loads(row["users"]),
            "approvers": json.loads(row["approvers"]),
            "version": row["version"],
        }

    def channels(self, pid):
        return [
            self.channel(*r)
            for r in self.db.execute(
                "SELECT chat,topic FROM channel_bindings WHERE project_id=? ORDER BY chat,topic",
                (pid,),
            )
        ]

    def save_channel(self, pid, body, remove=False):
        self.project(pid, active=True)
        if self.team(pid, body.teamId, active=not remove)["legacy"] or body.chat >= 0:
            invalid()
        if not remove and (
            not set(body.users) <= set(self.config.telegram_users)
            or not set(body.approvers) <= set(self.config.telegram_approvers) & set(body.users)
        ):
            denied()
        key = (body.chat, body.topic)
        old = self.db.execute(
            "SELECT * FROM channel_bindings WHERE chat=? AND topic=?", key
        ).fetchone()
        if (old and old["project_id"] != pid) or (remove and not old):
            raise Conflict("Channel must be unbound first")
        check_version(body.expectedVersion, old or {"version": 0})
        if remove and old["team_id"] != body.teamId:
            raise Conflict("Channel team changed")
        impact = self.affected(pid, channel=key) if old else []
        with self.store.atomic():
            self.db.execute("DELETE FROM channel_bindings WHERE chat=? AND topic=?", key)
            if not remove:
                self.db.execute(
                    "INSERT INTO channel_bindings VALUES(?,?,?,?,?,?,?)",
                    (
                        *key,
                        pid,
                        body.teamId,
                        encode(body.users),
                        encode(body.approvers),
                        # The next configuration event advances this monotonically,
                        # including after a complete removal and re-binding.
                        self.store.cursor() + 1,
                    ),
                )
            self.revoke(impact)
            self.changed(pid, "channel.updated", teamId=body.teamId, removed=remove)
        self.interrupt(impact)
        return {"removed": True} if remove else self.channel(*key)
