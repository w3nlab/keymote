.PHONY: client build-client test test-client

client:
	./apps/client/scripts/build-asr.sh "$(CURDIR)/apps/client/.build/asr"
	./apps/client/scripts/build-language.sh "$(CURDIR)/apps/client/.build/asr" -
	swift run --package-path apps/client Keymote

build-client:
	./apps/client/scripts/build-app.sh

test: test-client

test-client:
	swift test --package-path apps/client

UV ?= $(if $(wildcard .build/uv-tools/bin/uv),$(abspath .build/uv-tools/bin/uv),uv)
.PHONY: server-install server server-crew test-server smoke-server smoke-client baseline-server

server-install:
	cd apps/server && $(UV) sync --locked --extra crew

server:
	apps/server/scripts/run.sh

server-crew:
	KEYMOTE_ENGINE=crew apps/server/scripts/run.sh

test-server:
	cd apps/server && .venv/bin/python -m pytest -q

smoke-server:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py

baseline-server:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --baseline

.PHONY: server-local-model smoke-local-model smoke-proxy
.build/keymote-local-planner: apps/server/scripts/LocalPlanner.swift
	mkdir -p .build
	swiftc -parse-as-library -module-cache-path .build/team-swift-modules $< -o $@

server-local-model: .build/keymote-local-planner
	KEYMOTE_ENGINE=crew KEYMOTE_MODEL=apple-local KEYMOTE_WORKFLOW=plan apps/server/scripts/run.sh

smoke-local-model: .build/keymote-local-planner
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --local-model --client

smoke-proxy:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --proxy

smoke-client:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --client

.PHONY: smoke-client-faults
smoke-client-faults:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --client-faults

.PHONY: smoke-cli
smoke-cli:
	apps/server/.venv/bin/python apps/server/scripts/smoke_cli.py

.PHONY: test-gateway smoke-gateway test-all server-rehearsal

test-gateway:
	cd apps/im-gateway && go test ./...

smoke-gateway:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --gateway

test-all: test-client test-server test-gateway

server-rehearsal:
	KEYMOTE_ENGINE=crew KEYMOTE_MODEL=offline KEYMOTE_WORKFLOW=rehearsal apps/server/scripts/run.sh

.PHONY: smoke-approval smoke-restart smoke-restore
smoke-approval:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --approval

smoke-restart:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --approval --restart

smoke-restore:
	apps/server/.venv/bin/python apps/server/scripts/smoke_restore.py

.PHONY: smoke-cross smoke-reverse
smoke-cross:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --cross

smoke-reverse:
	apps/server/.venv/bin/python apps/server/scripts/smoke.py --reverse

.PHONY: smoke-multiproject smoke-asset-policy smoke-migration smoke-project-telegram smoke-project-crew smoke-demo

smoke-demo:
	apps/server/.venv/bin/python apps/server/scripts/smoke_projects.py --demo --crew

smoke-multiproject:
	apps/server/.venv/bin/python apps/server/scripts/smoke_projects.py

smoke-project-telegram:
	apps/server/.venv/bin/python apps/server/scripts/smoke_projects.py --telegram

smoke-project-crew:
	apps/server/.venv/bin/python apps/server/scripts/smoke_projects.py --crew

smoke-asset-policy:
	cd apps/server && .venv/bin/python -m pytest -q tests/test_projects.py

smoke-migration:
	cd apps/server && .venv/bin/python -m pytest -q tests/test_projects.py -k migration

.PHONY: preview-projects smoke-project-preview build-project-client

preview-projects smoke-project-preview:
	swift build --package-path apps/client --product Keymote
	apps/server/.venv/bin/python apps/server/scripts/smoke_projects.py --preview --crew $(if $(filter smoke-project-preview,$@),--check)

build-project-client:
	KEYMOTE_BUILD_P6=1 KEYMOTE_SIGNING_IDENTITY=- apps/client/scripts/build-app.sh
