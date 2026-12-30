import hashlib
import json
import os
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Settings:
    root: Path
    token: str
    project: str = "demo"
    engine: str = "demo"
    model: str = "offline"
    gateway_token: str = ""
    telegram_users: tuple[str, ...] = ()
    telegram_approvers: tuple[str, ...] = ()
    diagnostics: bool = False
    workflow: str = "plan"
    timeout: int = 180
    approval_ttl: int = 3600
    reworks: int = 2
    max_cli_calls: int = 6
    rehearsal_failures: int = 1
    coder: str = "codex"
    reviewer: str = "claude"
    files: tuple[str, ...] = ()
    repo: Path | None = None
    test_runner: Path | None = None
    asset_dir: Path | None = None
    slots: int = 2

    def __post_init__(self):
        if not 1 <= self.slots <= 8:
            raise ValueError("Set between one and eight execution slots")
        if self.asset_dir:
            root, folder = self.root.resolve(), self.asset_dir.resolve()
            if (
                not self.asset_dir.is_absolute()
                or not folder.is_dir()
                or folder.is_relative_to(root)
                or root.is_relative_to(folder)
            ):
                raise ValueError("Select a separate directory for approved local assets")
        if (
            len(self.token) < 24
            or not self.token.isascii()
            or not self.token.isprintable()
            or " " in self.token
        ):
            raise ValueError("Set KEYMOTE_TOKEN to at least 24 ASCII characters")
        if self.gateway_token and (
            len(self.gateway_token) < 24
            or self.gateway_token == self.token
            or not self.gateway_token.isascii()
            or not self.gateway_token.isprintable()
            or " " in self.gateway_token
        ):
            raise ValueError("Use a separate long gateway token")
        if any(
            not u.isascii() or not u.isdecimal() or u.startswith("0") for u in self.telegram_users
        ) or not set(self.telegram_approvers).issubset(self.telegram_users):
            raise ValueError("Use numeric Telegram user IDs and select approvers from those users")
        if self.engine not in {"demo", "crew"} or not self.project:
            raise ValueError("Invalid engine or project")
        if self.workflow not in {"plan", "rehearsal", "coding"}:
            raise ValueError("Unsupported workflow")
        if self.workflow == "coding":
            if not self.repo or not self.repo.is_absolute() or not self.repo.is_dir():
                raise ValueError("Select one absolute test repository")
            if (
                not self.test_runner
                or not self.test_runner.is_absolute()
                or not self.test_runner.is_file()
                or self.test_runner.resolve().is_relative_to(self.repo.resolve())
                or not os.access(self.test_runner, os.X_OK)
            ):
                raise ValueError("Configure a trusted test runner")
            if (
                not self.files
                or len(self.files) > 8
                or any(
                    Path(f).is_absolute()
                    or any(part.startswith(".") for part in Path(f).parts)
                    or f.startswith("-")
                    or f != str(Path(f))
                    or any(c in f for c in "*?[:")
                    for f in self.files
                )
            ):
                raise ValueError("Set an explicit list of relative, non-hidden text files")
            if not {self.coder, self.reviewer} <= {"claude", "codex"}:
                raise ValueError("Unsupported tool")
        if not 0 <= self.reworks <= 5:
            raise ValueError("Choose between zero and five rework rounds")
        if not 2 <= self.max_cli_calls <= 12:
            raise ValueError("Set the CLI call budget between 2 and 12")
        if self.diagnostics and (
            self.engine != "crew" or self.model not in {"offline", "apple-local"}
        ):
            raise ValueError("Direct AG-UI diagnostics require a local CrewAI provider")
        if self.timeout <= 0 or self.approval_ttl <= 0:
            raise ValueError("Timeouts must be positive")

    @property
    def execution_key(self):
        """Avoid running a queued request with a new provider, repository or tool policy."""
        fields = [self.project, self.workflow, self.engine, self.model]
        if self.workflow == "coding":
            fields.extend(
                (
                    str(self.repo.resolve()),
                    str(self.test_runner.resolve()),
                    self.files,
                    self.coder,
                    self.reviewer,
                    self.max_cli_calls,
                    self.reworks,
                )
            )
        return hashlib.sha256(json.dumps(fields).encode()).hexdigest()

    @classmethod
    def from_env(cls):
        env = os.getenv

        def ids(key):
            return tuple(x.strip() for x in env(key, "").split(",") if x.strip())

        return cls(
            root=Path(env("KEYMOTE_STATE", ".state")).resolve(),
            asset_dir=Path(env("KEYMOTE_ASSET_DIR")).resolve()
            if env("KEYMOTE_ASSET_DIR")
            else None,
            slots=int(env("KEYMOTE_SLOTS", "2")),
            token=env("KEYMOTE_TOKEN", ""),
            project=env("KEYMOTE_PROJECT", "demo"),
            engine=env("KEYMOTE_ENGINE", "demo"),
            model=env("KEYMOTE_MODEL", "offline"),
            gateway_token=env("KEYMOTE_GATEWAY_TOKEN", ""),
            telegram_users=ids("KEYMOTE_TELEGRAM_USERS"),
            telegram_approvers=ids("KEYMOTE_TELEGRAM_APPROVERS"),
            diagnostics=env("KEYMOTE_DIAGNOSTICS") == "1",
            workflow=env("KEYMOTE_WORKFLOW", "plan"),
            timeout=int(env("KEYMOTE_TIMEOUT", "180")),
            reworks=int(env("KEYMOTE_REWORKS", "2")),
            max_cli_calls=int(env("KEYMOTE_MAX_CLI_CALLS", "6")),
            coder=env("KEYMOTE_CODER", "codex"),
            reviewer=env("KEYMOTE_REVIEWER", "claude"),
            repo=Path(env("KEYMOTE_REPO")) if env("KEYMOTE_REPO") else None,
            files=ids("KEYMOTE_FILES"),
            test_runner=Path(env("KEYMOTE_TEST_RUNNER")) if env("KEYMOTE_TEST_RUNNER") else None,
            approval_ttl=int(env("KEYMOTE_APPROVAL_TTL", "3600")),
        )
