"""Development workflow. Rehearsals operate only on a disposable version page."""

import hashlib
import json
import os
from tempfile import TemporaryDirectory
from time import monotonic
from uuid import uuid4

from .deployer import run_directory
from .store import now
from .tools import ToolFailure, command, git, invoke

SAMPLE_SOURCE = "<!doctype html><title>Keymote</title>\n"
SAMPLE = (
    '<!doctype html><html lang="en"><title>Keymote</title><body>Build version: 1.0</body></html>\n'
)


class Development:
    def __init__(self, config, store, task):
        self.config = config
        self.store = store
        self.task = task
        self.id = task["id"]
        self.root = (
            run_directory(config.root, task)
            if not task.get("legacy", True)
            else config.root / "runs" / self.id
        )
        self.work = self.root / "workspace"
        self.branch = "keymote/" + self.id
        self.rehearsal = task["mode"] == "rehearsal"
        self.session = None
        self.history = []
        self.sessions = []
        self.commit = None
        self.review = ""
        self.attempt = 0

    def update(self, status, **changes):
        self.task = self.store.update(self.id, status=status, **changes)

    async def prepare(self):
        if self.root.resolve() != self.root:
            raise ToolFailure("PATH_DENIED")
        self.root.mkdir(mode=0o700, parents=True, exist_ok=not self.task.get("legacy", True))
        if self.rehearsal:
            repo = self.root / "sample"
            repo.mkdir()
            await git(repo, "init", "-q")
            (repo / "index.html").write_text(SAMPLE_SOURCE)
            await git(repo, "add", "index.html")
            await git(repo, "commit", "-qm", "Initial example")
        else:
            repo = self.config.repo
        self.base = await git(repo, "rev-parse", "--verify", "HEAD^{commit}")
        await git(repo, "worktree", "add", "-q", "-b", self.branch, str(self.work), self.base)

    async def code(self):
        self.update(
            "coding",
            branch=self.branch,
            baseline=self.base,
            attempt=self.attempt + 1,
            toolName="fixture" if self.rehearsal else self.config.coder,
        )
        if self.rehearsal:
            self.session = self.session or "fixture-" + uuid4().hex
            text = (
                SAMPLE
                if self.attempt >= self.config.rehearsal_failures
                else "<title>Missing version</title>\n"
            )
            (self.work / "index.html").write_text(text)
        else:
            await self.native_edit()
        await git(self.work, "add", "--", *self.files)
        staged = await git(self.work, "diff", "--cached", "--name-only", "-z")
        if staged:
            if not set(staged.rstrip("\0").split("\0")) <= set(self.files):
                raise ToolFailure("PATH_DENIED")
            await git(self.work, "commit", "-qm", f"Keymote {self.id} attempt {self.attempt + 1}")
        self.commit = await git(self.work, "rev-parse", "HEAD")
        self.attempt += 1

    @property
    def files(self):
        return ("index.html",) if self.rehearsal else self.config.files

    def selected_files(self):
        result = {}
        for name in self.files:
            path = self.work / name
            if path.resolve() != path or not path.is_relative_to(self.work) or ".git" in path.parts:
                raise ToolFailure("PATH_DENIED")
            if path.exists() and (not path.is_file() or path.stat().st_size > 64000):
                raise ToolFailure("FILE_LIMIT")
            result[name] = path.read_text() if path.exists() else ""
        return result

    async def ask(self, role, tool, prompt, session=None):
        if len(self.sessions) >= self.config.max_cli_calls:
            raise ToolFailure("CLI_BUDGET")
        started = monotonic()
        record = {
            "tool": tool,
            "role": role,
            "startedAt": now(),
            "attempt": self.attempt + (role == "coder"),
            "uid": os.getuid(),
            "directory": str(self.work.relative_to(self.config.root)),
            "resumedFrom": session,
            "exitCode": None,
        }
        self.sessions.append(record)
        self.store.update(self.id, sessions=self.sessions)
        try:
            sid, reply = await invoke(tool, self.work, prompt, session, record=record)
            record.update(sessionId=sid, exitCode=0)
            return sid, reply
        finally:
            record["durationMs"] = round((monotonic() - started) * 1000)
            self.store.update(self.id, sessions=self.sessions)

    async def native_edit(self):
        # The agent cannot write directly. Apply only the configured text files.
        files = self.selected_files()
        prompt = json.dumps(
            {
                "request": self.task["prompt"],
                "plan": self.task["output"],
                "feedback": self.review,
                "files": files,
                "instructions": "Return only a JSON object mapping changed paths to full UTF-8 text. No markdown.",
            },
            ensure_ascii=False,
        )
        self.session, response = await self.ask("coder", self.config.coder, prompt, self.session)
        self.store.update(self.id, sessionId=self.session)
        edits = json.loads(response)
        if not isinstance(edits, dict) or not edits or not edits.keys() <= files.keys():
            raise ToolFailure("INVALID_EDITS")
        self.selected_files()
        for name, text in edits.items():
            if not isinstance(text, str) or len(text.encode()) > 64000 or "\x00" in text:
                raise ToolFailure("INVALID_EDITS")
            (self.work / name).write_text(text)

    async def validate(self, delta):
        start = monotonic()
        if self.rehearsal:
            name = "check-version-page"
            content = await git(self.work, "show", self.commit + ":index.html")
            passed = content == SAMPLE.rstrip() and "+<!doctype html>" in delta
            status, output = (0 if passed else 1), content.encode()
        else:
            # Materialize only the immutable candidate, without the writer's Git
            # metadata, build caches or local files. The runner may change this copy.
            name = self.config.test_runner.name
            with TemporaryDirectory(prefix="validation-", dir=self.root) as checkout:
                await git(
                    self.work,
                    "--work-tree=" + checkout,
                    "restore",
                    "--source=" + self.commit,
                    "--worktree",
                    "--",
                    ":/",
                )
                status, output = await command(
                    [str(self.config.test_runner), checkout, self.commit], checkout
                )
            if status < 0:
                raise ToolFailure("TEST_INTERRUPTED")
        return {
            "command": name,
            "exitCode": status,
            "durationMs": round((monotonic() - start) * 1000),
            "evidenceDigest": hashlib.sha256(output).hexdigest(),
        }

    async def inspect(self):
        delta = await git(self.work, "diff", "--no-ext-diff", self.base, self.commit, "--")
        self.update("reviewing", sessionId=self.session, commit=self.commit, diff=delta[:32000])
        check = await self.validate(delta)
        self.store.update(self.id, validation=check)
        if self.rehearsal:
            ok = check["exitCode"] == 0
            self.review = (
                "版本页面检查通过。"
                if ok
                else "index.html 缺少构建版本，需显示 Build version: 1.0。"
            )
            reviewer = "fixture-" + uuid4().hex
        else:
            reviewer, verdict = await self.ask(
                "reviewer",
                self.config.reviewer,
                json.dumps(
                    {
                        "request": self.task["prompt"],
                        "baseline": self.base,
                        "candidate": self.commit,
                        "acceptance": self.task["acceptance"],
                        "validation": check,
                        "diff": delta,
                        "instructions": 'Review independently. Return only JSON {"approved":bool,"notes":str}.',
                    }
                ),
            )
            if reviewer == self.session or any(
                item["reviewer"] == reviewer for item in self.history
            ):
                raise ToolFailure("REVIEW_NOT_INDEPENDENT")
            result = json.loads(verdict)
            ok = result.get("approved") is True
            self.review = str(result["notes"])[:4000]
            if check["exitCode"] != 0:
                ok = False
                self.review += f"\nValidation failed (exit {check['exitCode']})."
            if (await git(self.work, "rev-parse", "HEAD")) != self.commit:
                raise ToolFailure("COMMIT_CHANGED")
            if await git(self.work, "status", "--porcelain"):
                raise ToolFailure("WORKSPACE_CHANGED")
        self.history.append(
            {
                "attempt": self.attempt,
                "commit": self.commit,
                "reviewer": reviewer,
                "approved": ok,
                "notes": self.review,
                "validation": check,
            }
        )
        self.store.update(self.id, review=self.review, reviews=self.history)
        return ok

    async def run(self):
        await self.prepare()
        return await self.iterate()

    async def iterate(self):
        while True:
            await self.code()
            if await self.inspect():
                return True
            if self.attempt > self.config.reworks:
                self.update("needs_attention", error="REWORK_LIMIT")
                return False
