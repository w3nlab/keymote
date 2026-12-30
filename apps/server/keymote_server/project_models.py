"""Small explicit v2 input contracts. IDs and execution identities are assigned by the server."""

from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, model_validator

Name = Annotated[str, Field(min_length=1, max_length=64, pattern=r"^[^\x00-\x1f\x7f]+$")]
Identifier = Annotated[str, Field(pattern=r"^[0-9a-f]{32}$")]
Version = Annotated[int, Field(ge=1)]
Action = Literal[
    "document.read",
    "document.write",
    "report.read",
    "code.read",
    "code.write",
    "server.check",
    "application.submit",
    "data.read",
]
Actions = Annotated[list[Action], Field(max_length=8)]
Workflow = Literal["plan", "coding", "rehearsal"]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True, strict=True)


class ProjectCreate(Input):
    name: Name
    description: str = Field(default="", max_length=3000)


class Versioned(Input):
    expectedVersion: Version


class ProjectUpdate(Versioned):
    name: Name | None = None
    description: str | None = Field(default=None, max_length=3000)
    archived: bool | None = None


class Role(Input):
    id: Identifier | None = None
    name: Name
    instructions: str = Field(default="", max_length=1000)
    tools: list[Literal["read", "write"]] = Field(default_factory=lambda: ["read"], max_length=2)


Roles = Annotated[list[Role], Field(min_length=1, max_length=8)]


class Definition(Input):
    workflow: Workflow = "plan"
    model: Literal["server", "offline"] = "server"
    roles: Roles


class TemplateCreate(Definition):
    name: Name


class TemplateVersion(Definition, Versioned):
    pass


class TeamCreate(Input):
    name: Name
    templateId: Identifier
    templateVersion: Version | None = None


class TeamUpdate(Versioned):
    name: Name | None = None
    enabled: bool | None = None
    roles: Roles | None = None
    workflow: Workflow | None = None
    model: Literal["server", "offline"] | None = None
    templateVersion: Version | None = None


class AssetCreate(Input):
    name: Name
    kind: Literal["document", "folder", "repository", "report", "server", "application", "database"]
    adapter: Literal["inline", "file", "git", "sample", "simulation", "none"] = "none"
    reference: str = Field(default="", max_length=256)
    content: str = Field(default="", max_length=16000)


class AssetUpdate(Versioned):
    name: Name | None = None
    enabled: bool | None = None
    reference: str | None = Field(default=None, max_length=256)
    content: str | None = Field(default=None, max_length=16000)


class BindingCreate(Input):
    assetId: Identifier
    scope: str = Field(min_length=1, max_length=256)
    allowedActions: Actions
    approvalActions: Actions = []


class BindingUpdate(Versioned):
    scope: str | None = Field(default=None, min_length=1, max_length=256)
    allowedActions: Actions | None = None
    approvalActions: Actions | None = None
    active: bool | None = None


class Rule(Input):
    allow: Actions = []
    deny: Actions = []
    approval: Actions = []

    @model_validator(mode="after")
    def check(self):
        if not set(self.approval) <= set(self.allow):
            raise ValueError("An approval cannot add an action")
        return self


class RoleRule(Rule):
    roleId: Identifier


class Grant(Rule):
    bindingId: Identifier
    teamId: Identifier
    roles: list[RoleRule] | None = Field(default=None, max_length=8)


class GrantChange(Versioned):
    grants: list[Grant] = Field(min_length=1, max_length=128)


class Selection(Input):
    bindingId: Identifier
    actions: Actions
    # A complete replacement for the single authorised file, in an isolated test copy.
    candidate: (
        Annotated[str, StringConstraints(strip_whitespace=False, min_length=1, max_length=16000)]
        | None
    ) = None


class Handoff(Input):
    taskId: Identifier
    operationId: Identifier
    digest: str = Field(pattern=r"^[0-9a-f]{64}$")


class Origin(Input):
    chat: int = Field(lt=0, ge=-(2**63))
    topic: int = Field(default=0, ge=0, lt=2**63)
    message: int = Field(gt=0, lt=2**63)


class ProjectTask(Input):
    teamId: Identifier
    source: Literal["mac", "voice", "telegram"] = "mac"
    prompt: str = Field(min_length=1, max_length=8000)
    assets: list[Selection] = Field(default_factory=list, max_length=8)
    handoff: Handoff | None = None
    presentOnMac: bool = False
    telegram: Origin | None = None


class Decision(Input):
    decision: Literal["approve", "reject", "revoke"]
    taskId: Identifier
    digest: str = Field(min_length=1, max_length=128)
    commit: str | None = None
    environment: str | None = None


class Knowledge(Input):
    title: Name
    content: str = Field(min_length=1, max_length=4000)
    teamId: Identifier | None = None
    sources: list[Identifier] = Field(default_factory=list, max_length=8)


class Channel(Input):
    chat: int = Field(lt=0, ge=-(2**63))
    topic: int = Field(default=0, ge=0, lt=2**63)
    teamId: Identifier
    users: list[Annotated[str, Field(pattern="^[1-9][0-9]{0,18}$")]] = Field(
        min_length=1, max_length=100
    )
    approvers: list[str] = Field(default_factory=list, max_length=100)
    expectedVersion: int = Field(default=0, ge=0)
