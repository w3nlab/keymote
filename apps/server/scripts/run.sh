#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")/.."
export KEYMOTE_STATE="${KEYMOTE_STATE:-$PWD/.state}"
mkdir -p "$KEYMOTE_STATE"
if [ -z "${KEYMOTE_TOKEN:-}" ]; then
    if [ ! -s "$KEYMOTE_STATE/token" ]; then
        .venv/bin/python -c 'import secrets; print(secrets.token_urlsafe(32))' > "$KEYMOTE_STATE/token"
    fi
    KEYMOTE_TOKEN=$(cat "$KEYMOTE_STATE/token")
    export KEYMOTE_TOKEN
    echo "Client token file: $KEYMOTE_STATE/token"
fi
export CREWAI_STORAGE_DIR="$KEYMOTE_STATE/crewai"
exec .venv/bin/uvicorn keymote_server.app:create_app --factory --host 127.0.0.1 \
    --port "${KEYMOTE_PORT:-8765}" --workers 1 --no-access-log --timeout-graceful-shutdown 5
