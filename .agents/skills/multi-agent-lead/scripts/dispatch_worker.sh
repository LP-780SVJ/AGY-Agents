#!/usr/bin/env bash
set -euo pipefail

# Asynchronous multi-agent worker dispatcher (Architecture 2: Hybrid Duo + optional Phase 2 workers)
# Usage:
#   dispatch_worker.sh <task_id> <worker> <prompt_file> [mode]
# Arguments:
#   task_id     Alphanumeric and hyphen only (e.g. plan-order-retry, task-01-api)
#   worker      codex | codex-lite | deepseek | doubao | doubao-cli
#   prompt_file Path to a readable Markdown/text prompt file
#   mode        readonly | write (default: write)

usage() {
  echo "Usage: $0 <task_id(alnum+hyphen)> <codex|codex-lite|deepseek|doubao|doubao-cli> <prompt_file> [readonly|write]" >&2
  exit 2
}

[[ $# -lt 3 || $# -gt 4 ]] && usage

TASK_ID="$1"
WORKER="$2"
PROMPT_FILE="$3"
MODE="${4:-write}"

if [[ ! "$TASK_ID" =~ ^[A-Za-z0-9-]+$ ]]; then
  echo "ERROR: invalid task_id '$TASK_ID' (only A-Z, a-z, 0-9, and '-' allowed)" >&2
  exit 2
fi

if [[ "$MODE" != "readonly" && "$MODE" != "write" ]]; then
  echo "ERROR: invalid mode '$MODE' (expected 'readonly' or 'write')" >&2
  exit 2
fi

if [[ ! -f "$PROMPT_FILE" || ! -r "$PROMPT_FILE" ]]; then
  echo "ERROR: prompt file not readable: $PROMPT_FILE" >&2
  exit 2
fi

# Resolve prompt file to absolute path before cd into workdir
PROMPT_DIR="$(cd "$(dirname "$PROMPT_FILE")" && pwd)"
PROMPT_ABS="$PROMPT_DIR/$(basename "$PROMPT_FILE")"

REPO_ROOT="$(git rev-parse --show-toplevel)"
RUN_ROOT="$(dirname "$REPO_ROOT")/agent-runs"
LOG_DIR="$RUN_ROOT/logs/$TASK_ID"
mkdir -p "$LOG_DIR"

if [[ "$MODE" == "readonly" ]]; then
  WORKDIR="$REPO_ROOT"
else
  WORKDIR="$RUN_ROOT/wt-$TASK_ID"
  BRANCH="agent/$TASK_ID"
  if [[ -e "$WORKDIR" || -L "$WORKDIR" ]]; then
    echo "ERROR: worktree path already exists: $WORKDIR" >&2
    exit 1
  fi
  git -C "$REPO_ROOT" worktree add -b "$BRANCH" "$WORKDIR" HEAD >/dev/null
fi

OUT_FILE="$LOG_DIR/result.md"
EVENT_FILE="$LOG_DIR/events.jsonl"
ERR_FILE="$LOG_DIR/stderr.log"
STATUS_FILE="$LOG_DIR/status.json"

cat > "$STATUS_FILE" <<EOF
{"task_id":"$TASK_ID","worker":"$WORKER","mode":"$MODE","workdir":"$WORKDIR","status":"running"}
EOF

# Optional env:
#   CODEX_DISABLE_MCPS  Comma-separated MCP server names ALREADY defined in ~/.codex/config.toml
#                       to disable in parallel workers (e.g. "browser,postgres"). Never pass an
#                       undefined MCP name or Codex >=0.177 will fail with "invalid transport".

CODEX_MCP_FLAGS=()
if [[ -n "${CODEX_DISABLE_MCPS:-}" ]]; then
  IFS=',' read -r -a _mcps <<< "$CODEX_DISABLE_MCPS"
  for _mcp in "${_mcps[@]}"; do
    [[ -n "$_mcp" ]] && CODEX_MCP_FLAGS+=(-c "mcp_servers.${_mcp}.enabled=false")
  done
fi

(
  cd "$WORKDIR"
  set +e
  RESULT_TARGET="$OUT_FILE"
  case "$WORKER" in
    codex)
      SANDBOX_FLAG="workspace-write"
      [[ "$MODE" == "readonly" ]] && SANDBOX_FLAG="read-only"
      # 1) Read prompt from stdin (-) to avoid shell length/quoting errors
      # 2) Explicit -c approval_policy=never guards against Codex v0.174.0+ approval policy reversal
      # 3) Optionally disable configured MCPs via CODEX_DISABLE_MCPS to avoid duplicate stdio processes
      codex exec \
        --sandbox "$SANDBOX_FLAG" \
        -c approval_policy=never \
        ${CODEX_MCP_FLAGS[@]+"${CODEX_MCP_FLAGS[@]}"} \
        --json -o "$OUT_FILE" - < "$PROMPT_ABS" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    codex-lite)
      SANDBOX_FLAG="workspace-write"
      [[ "$MODE" == "readonly" ]] && SANDBOX_FLAG="read-only"
      codex exec \
        --sandbox "$SANDBOX_FLAG" \
        -c approval_policy=never \
        ${CODEX_MCP_FLAGS[@]+"${CODEX_MCP_FLAGS[@]}"} \
        -m gpt-6-luna \
        --json -o "$OUT_FILE" - < "$PROMPT_ABS" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    deepseek)
      # [Optional Phase 2 / Architecture 3] Route DeepSeek V4.1 Flash via OpenCode
      RESULT_TARGET="$EVENT_FILE"
      opencode run --model deepseek/deepseek-v4-flash --format json < "$PROMPT_ABS" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    doubao)
      # [Optional Phase 2 / Architecture 3] Route Volcengine Ark Doubao-Seed-Code via OpenCode
      RESULT_TARGET="$EVENT_FILE"
      opencode run --model volcengine/doubao-seed-code --format json < "$PROMPT_ABS" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    doubao-cli)
      # [Optional Phase 2 / Architecture 3] Direct @bytedance/doubao-cli headless stream-json
      RESULT_TARGET="$EVENT_FILE"
      doubao -p "$(cat "$PROMPT_ABS")" --output-format stream-json >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    *)
      echo "Unknown worker: $WORKER" >&2
      RC=2
      ;;
  esac

  # Guard against Codex v0.172-0.174 exit-code-0 silent/empty-output false positives
  if [[ "$RC" -eq 0 && ("$WORKER" == "codex" || "$WORKER" == "codex-lite") ]]; then
    if grep -qE '"type"[[:space:]]*:[[:space:]]*"turn\.failed"' "$EVENT_FILE" \
      || ! grep -qE '"type"[[:space:]]*:[[:space:]]*"turn\.completed"' "$EVENT_FILE" \
      || [[ ! -s "$OUT_FILE" ]]; then
      RC=10
    fi
  fi

  FINAL_STATUS="failed"
  [[ "$RC" -eq 0 ]] && FINAL_STATUS="completed"
  cat > "$STATUS_FILE" <<EOF
{"task_id":"$TASK_ID","worker":"$WORKER","mode":"$MODE","workdir":"$WORKDIR","status":"$FINAL_STATUS","exit_code":$RC,"result":"$RESULT_TARGET","events":"$EVENT_FILE","stderr":"$ERR_FILE"}
EOF
) &

PID=$!
echo "{\"task_id\":\"$TASK_ID\",\"pid\":$PID,\"workdir\":\"$WORKDIR\",\"status_file\":\"$STATUS_FILE\",\"log_dir\":\"$LOG_DIR\"}"
