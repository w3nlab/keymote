"""A new task context for every run. Tools receive validated values, never model-generated paths."""

from time import monotonic

from . import handoff
from .assets import digest, effective, read_file, safe_path
from .deployer import run_directory
from .store import encode
from .task_policy import consume, require_current, run_config
from .tools import ToolFailure, command, git


async def repository_text(config, asset, binding):
    folder = config.asset_dir / safe_path(asset["reference"])
    file = safe_path(binding["scope"])
    if (
        folder.resolve() != folder
        or not (folder / ".git").is_dir()
        or (folder / ".git").is_symlink()
        or not folder.is_relative_to(config.asset_dir)
    ):
        raise ToolFailure("ASSET_UNAVAILABLE")
    base = await git(folder, "rev-parse", "--verify", "HEAD^{commit}")
    # Read only a regular Git blob in the approved tree, not working tree symlinks.
    info = await git(folder, "ls-tree", base, "--", str(file))
    if not info.startswith(("100644 blob ", "100755 blob ")):
        raise ToolFailure("PATH_DENIED")
    oid = info.split()[2]
    status, data = await command(["git", "cat-file", "blob", oid], folder, limit=32000)
    if status or b"\x00" in data:
        raise ToolFailure("ASSET_UNAVAILABLE")
    return data.decode(), base


async def isolated_candidate(registry, task, root, scope, old, new, source_commit):
    """Build an isolated single-file candidate. No source-tree writes, remote, hooks or CLI credentials."""
    if old == new:
        raise ToolFailure("EMPTY_CHANGE")
    checkout = root / "workspace"
    checkout.mkdir(mode=0o700)
    relative = safe_path(scope)
    target = checkout / relative
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    await git(checkout, "init", "-q")
    target.write_text(old)
    await git(checkout, "add", "--", str(relative))
    await git(checkout, "commit", "-qm", "Approved input")
    base = await git(checkout, "rev-parse", "HEAD")
    require_current(registry, registry.store.get(task["id"]))
    branch = "keymote/" + task["id"]
    await git(checkout, "checkout", "-qb", branch)
    target.write_text(new)
    await git(checkout, "add", "--", str(relative))
    await git(checkout, "commit", "-qm", "Isolated task candidate")
    commit = await git(checkout, "rev-parse", "HEAD")
    started = monotonic()
    await git(checkout, "diff", "--check", base, commit)
    duration = round((monotonic() - started) * 1000)
    delta = await git(checkout, "diff", "--no-ext-diff", base, commit, "--")
    return {
        "baseline": base,
        "sourceCommit": source_commit,
        "branch": branch,
        "commit": commit,
        "diff": delta[:32000],
        "validation": {
            "command": "git diff --check",
            "exitCode": 0,
            "durationMs": duration,
            "evidenceDigest": digest(delta),
        },
    }


class TeamRun:
    def __init__(self, registry, task, planner):
        self.registry = registry
        self.store = registry.store
        self.task = task
        self.tid = task["id"]
        self.config = run_config(registry, task)
        self.planner = planner
        self.root = run_directory(self.config.root, task)
        self.inputs = {}
        self.receipts = []
        self.writes = []
        self.steps = []
        self.snapshots = {}
        self.permissions = {}

    def verify(self):
        require_current(self.registry, self.store.get(self.tid))

    async def prepare(self):
        self.verify()
        if self.root.resolve() != self.root:
            raise ToolFailure("PATH_DENIED")
        self.root.mkdir(mode=0o700, parents=True, exist_ok=False)
        (self.root / "artifacts").mkdir(mode=0o700)
        if self.task.get("handoff"):
            key, material, self.receipts = handoff.receive(self.registry, self.task)
            self.inputs[key] = material
            self.permissions[key] = {self.task["operations"][0]["roleId"]}
            self.store.update(self.tid, toolReceipts=self.receipts)
            return
        for request in self.task["operations"]:
            # A read is spent here. Writes are spent immediately before the operation.
            b = self.registry.binding(self.task["projectId"], request["bindingId"])
            a = self.registry.asset(b["assetId"])
            key = b["id"]
            if not request["action"].endswith(".read"):
                self.writes.append((request, b, a))
                continue
            op = consume(self.registry, self.tid, request["id"])
            adapter = a["adapter"]
            if adapter == "inline":
                text = a["content"]
            elif adapter == "file":
                text = read_file(self.config, a, b)
            elif adapter == "git":
                text, base = await repository_text(self.config, a, b)
                self.snapshots[key] = (text, base)
            elif adapter == "sample":
                text = "Local version page fixture. Acceptance criterion: Build version: 1.0"
            elif adapter == "simulation":
                text = "本地模拟数据，未连接实际业务系统。"
            else:
                raise ToolFailure("ASSET_UNAVAILABLE")
            self.verify()
            self.inputs[key] = {"name": b["name"], "scope": b["scope"], "content": text}
            self.receipts.append(
                {
                    "id": op["id"],
                    "action": op["action"],
                    "result": "read",
                    "bytes": len(text.encode()),
                }
            )
            team = self.registry.team(self.task["projectId"], self.task["teamId"])
            roles = effective(team, b, self.registry.grant(key, self.task["teamId"]))
            # A role which needs its own approval cannot borrow another role's approval.
            self.permissions[key] = {
                r["roleId"]
                for r in roles
                if r["action"] == op["action"]
                and r["roleId"] in self.task.get("readers", {}).get(key, [op["roleId"]])
                and (not r["approval"] or r["roleId"] == op["roleId"])
            }
        if sum(len(v["content"]) for v in self.inputs.values()) > 48000:
            raise ToolFailure("CONTEXT_LIMIT")
        self.store.update(self.tid, toolReceipts=self.receipts)

    def notes(self, visible):
        docs = self.registry.notes(self.task["projectId"])
        result = []
        for note in docs:
            if note["id"] not in self.task["noteIds"] or note["teamId"] not in (
                None,
                self.task["teamId"],
            ):
                continue
            for source in note["sources"]:
                if source["id"] not in visible:
                    break
                b = self.registry.binding(self.task["projectId"], source["id"])
                if (b["version"], b["assetVersion"]) != (source["version"], source["assetVersion"]):
                    break
            else:
                result.append({"title": note["title"], "content": note["content"]})
        if len(encode(result)) > 16000:
            raise ToolFailure("CONTEXT_LIMIT")
        return result

    async def perform(self):
        await self.prepare()
        task = self.task
        previous = []
        length = 0
        for role in task["execution"]["roles"]:
            self.verify()
            rid = role["id"]
            (self.root / "roles" / rid).mkdir(mode=0o700, parents=True)
            visible = {key for key, ids in self.permissions.items() if rid in ids}
            inputs = [data for key, data in self.inputs.items() if key in visible]
            # Transfer a prior answer only if the recipient can see all its inputs.
            context = {
                "project": task["execution"]["description"],
                "team": task["teamName"],
                "role": role["name"],
                "assignment": role["instructions"],
                "request": task["prompt"],
                "materials": inputs,
                "notes": self.notes(visible),
                "prior": [v for sources, v in previous if sources <= visible],
            }
            prompt = encode(context)
            marker = {"roleId": rid, "name": role["name"], "status": "running"}
            self.steps.append(marker)
            self.store.update(self.tid, roleSteps=self.steps)
            yield ("\n\n" if previous else "") + "【" + role["name"] + "】\n"
            answer = ""
            if self.config.engine == "crew":
                from .crew import plan

                stream = (
                    plan(prompt, self.config.model, role=role)
                    if self.planner is plan
                    else self.planner(prompt, self.config.model)
                )
            else:
                stream = self.planner(prompt, self.config.model)
            async for delta in stream:
                self.verify()
                if not delta:
                    continue
                length += len(delta)
                if length > 30000:
                    raise ToolFailure("OUTPUT_LIMIT")
                answer += delta
                yield delta
            if not answer:
                raise ToolFailure("EMPTY_RESPONSE")
            marker["status"] = "succeeded"
            previous.append((visible, {"name": role["name"], "answer": answer}))
            self.store.update(self.tid, roleSteps=self.steps)
        answers = {
            r["id"]: v["answer"]
            for r, (_, v) in zip(task["execution"]["roles"], previous, strict=True)
        }
        for request, b, a in self.writes:
            self.verify()
            op = consume(self.registry, self.tid, request["id"])
            key = b["id"]
            action = op["action"]
            receipt = {"id": op["id"], "action": action}
            if action == "document.write":
                # Never overwrite a shared original. The deliverable stays with the task.
                text = answers[op["roleId"]]
                path = self.root / "artifacts" / (op["id"] + ".txt")
                path.write_text(text)
                receipt.update(result="draft", bytes=len(text.encode()), digest=digest(text))
            elif action == "code.write" and a["adapter"] == "git":
                old, base = self.snapshots[key]
                patch = await isolated_candidate(
                    self.registry, task, self.root, b["scope"], old, task["candidates"][key], base
                )
                self.verify()
                self.store.update(self.tid, **patch)
                receipt.update(result="candidate", digest=patch["commit"])
            elif action == "code.write" and a["adapter"] == "sample":
                receipt.update(result="rehearsal")
            elif action in {"application.submit", "server.check"} and a["adapter"] == "simulation":
                receipt.update(result="simulated")
                (self.root / "artifacts" / (op["id"] + ".json")).write_text(encode(receipt))
            else:
                raise ToolFailure("ASSET_UNAVAILABLE")
            self.receipts.append(receipt)
            self.store.update(self.tid, toolReceipts=self.receipts)
