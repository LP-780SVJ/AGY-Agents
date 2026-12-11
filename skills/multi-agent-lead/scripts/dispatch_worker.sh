#!/usr/bin/env bash
set -euo pipefail

# Asynchronous multi-agent worker dispatcher (Architecture 2: Hybrid Duo)
# Compatible with macOS default /bin/bash (Bash 3.2), Linux Bash, and Windows WSL2.
#
# Subcommands:
#   dispatch_worker.sh <task_id> <worker> <prompt_file> [readonly|write]
#   dispatch_worker.sh --resume <task_id> <prompt_file> [--model <MODEL>] [--force]
#   dispatch_worker.sh --status <task_id>
#   dispatch_worker.sh --list [--json]
#   dispatch_worker.sh --logs <task_id> [--tail N] [--events|--stderr]
#   dispatch_worker.sh --cancel <task_id>
#   dispatch_worker.sh --cleanup <task_id> [--delete-branch] [--force]
#   dispatch_worker.sh --run-root
#   dispatch_worker.sh -h|--help
#
# Environment Variables (all optional):
#   AGY_AGENT_RUNS_DIR      Override external runtime root (default: ../agent-runs/<repo-name>)
#   CODEX_MODEL             Explicit model for `codex` worker (default: user's codex config)
#   CODEX_LITE_MODEL        Model for `codex-lite` worker (default: gpt-6-luna)
#   CODEX_REASONING_EFFORT  Optional reasoning effort (passes -c model_reasoning_effort=<val>)
#   CODEX_DISABLE_MCPS      Comma-separated MCP names ALREADY defined in ~/.codex/config.toml
#                           (never pass undefined names; Codex >=0.177 fails with invalid transport)
#   DEEPSEEK_MODEL          OpenCode model ID for `deepseek` (default: deepseek/deepseek-v4-flash)
#   DOUBAO_MODEL            OpenCode model ID for `doubao` (default: volcengine/doubao-seed-code)
#   WORKER_TIMEOUT_SECONDS  Hard wall-clock timeout per run in seconds (default: 900; 0 disables)
#   MAX_CONCURRENT_WORKERS  Max concurrent live workers per repo (default: 4; 0 disables)
#   WORKER_MAX_RETRIES      Max --resume repair retries after initial run (default: 2)

usage() {
  cat <<'EOF'
Usage:
  dispatch_worker.sh <task_id> <codex|codex-lite|deepseek|doubao|doubao-cli> <prompt_file> [readonly|write]
  dispatch_worker.sh --resume <task_id> <prompt_file> [--model <MODEL>] [--force]
  dispatch_worker.sh --status <task_id>
  dispatch_worker.sh --list [--json]
  dispatch_worker.sh --logs <task_id> [--tail N] [--events|--stderr]
  dispatch_worker.sh --cancel <task_id>
  dispatch_worker.sh --cleanup <task_id> [--delete-branch] [--force]
  dispatch_worker.sh --run-root
  dispatch_worker.sh -h|--help

Notes:
  - task_id allows only A-Z, a-z, 0-9, and '-' (e.g. plan-auth, task-01-api).
  - All plans, logs, and worktrees live outside the target repo under:
      ${AGY_AGENT_RUNS_DIR:-../agent-runs/<repo-name>}
  - Defaults: WORKER_TIMEOUT_SECONDS=900, MAX_CONCURRENT_WORKERS=4, WORKER_MAX_RETRIES=2.
EOF
}

usage_error() {
  local msg="${1:-Invalid arguments.}"
  printf 'ERROR: %s\n\n' "$msg" >&2
  usage >&2
  exit 2
}

validate_task_id() {
  local tid="$1"
  if [[ ! "$tid" =~ ^[A-Za-z0-9-]+$ ]]; then
    usage_error "invalid task_id '$tid' (only A-Z, a-z, 0-9, and '-' allowed)"
  fi
}

validate_nonneg_int() {
  local name="$1" val="$2"
  if [[ ! "$val" =~ ^[0-9]+$ ]]; then
    printf 'ERROR: %s must be a non-negative integer (got "%s")\n' "$name" "$val" >&2
    exit 2
  fi
}

now_utc() {
  date -u '+%Y-%m-%dT%H:%M:%SZ'
}

json_escape() {
  local s="$1" i ch out=""
  for ((i = 0; i < ${#s}; i++)); do
    ch="${s:i:1}"
    case "$ch" in
      '"') out="${out}\\\"" ;;
      '\') out="${out}\\\\" ;;
      $'\n') out="${out}\\n" ;;
      $'\r') out="${out}\\r" ;;
      $'\t') out="${out}\\t" ;;
      *) out="${out}${ch}" ;;
    esac
  done
  printf '%s' "$out"
}

read_json_str() {
  local file="$1" key="$2"
  [[ -f "$file" ]] || return 0
  awk -v k="$key" '
    {
      pat = "\"" k "\"[[:space:]]*:[[:space:]]*\""
      if (match($0, pat)) {
        rest = substr($0, RSTART + RLENGTH)
        out = ""
        esc = 0
        for (i = 1; i <= length(rest); i++) {
          c = substr(rest, i, 1)
          if (esc) {
            if (c == "n") out = out "\n"
            else if (c == "t") out = out "\t"
            else if (c == "r") out = out "\r"
            else out = out c
            esc = 0
          } else if (c == "\\") {
            esc = 1
          } else if (c == "\"") {
            print out
            exit
          } else {
            out = out c
          }
        }
      }
    }
  ' "$file"
}

read_json_int() {
  local file="$1" key="$2"
  [[ -f "$file" ]] || return 0
  awk -v k="$key" '
    {
      pat = "\"" k "\"[[:space:]]*:[[:space:]]*-?[0-9]+"
      if (match($0, pat)) {
        seg = substr($0, RSTART, RLENGTH)
        sub(/^[^:]*:[[:space:]]*/, "", seg)
        print seg
        exit
      }
    }
  ' "$file"
}

extract_thread_id() {
  local ev_file="$1"
  [[ -f "$ev_file" ]] || return 0
  awk '
    /"thread_id"[[:space:]]*:[[:space:]]*"/ {
      if (match($0, /"thread_id"[[:space:]]*:[[:space:]]*"[^"]+"/)) {
        seg = substr($0, RSTART, RLENGTH)
        sub(/^[^:]*:[[:space:]]*"/, "", seg)
        sub(/"$/, "", seg)
        print seg
        exit
      }
    }
  ' "$ev_file"
}

is_pid_alive() {
  local p="$1"
  [[ "$p" =~ ^[0-9]+$ ]] && [[ "$p" -gt 0 ]] && kill -0 "$p" 2>/dev/null
}

resolve_repo_context() {
  if ! REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || [[ -z "$REPO_ROOT" ]]; then
    printf 'ERROR: not inside a Git working tree.\n' >&2
    exit 1
  fi
  REPO_NAME="$(basename "$REPO_ROOT")"
  if [[ -n "${AGY_AGENT_RUNS_DIR:-}" ]]; then
    RUN_ROOT="$AGY_AGENT_RUNS_DIR"
  else
    RUN_ROOT="$(dirname "$REPO_ROOT")/agent-runs/$REPO_NAME"
  fi
}

write_status_json() {
  local status_file="$1"
  local task_id="$2" worker="$3" mode="$4" workdir="$5" status="$6"
  local exit_code="$7" attempt="$8" pid="$9" child_pid="${10}"
  local model="${11}" thread_id="${12}" started_at="${13}" finished_at="${14}"
  local result_path="${15}" events_path="${16}" stderr_path="${17}"
  local tmp_file="${status_file}.tmp.$$"

  printf '{' > "$tmp_file"
  printf '"task_id":"%s",' "$(json_escape "$task_id")" >> "$tmp_file"
  printf '"worker":"%s",' "$(json_escape "$worker")" >> "$tmp_file"
  printf '"mode":"%s",' "$(json_escape "$mode")" >> "$tmp_file"
  printf '"workdir":"%s",' "$(json_escape "$workdir")" >> "$tmp_file"
  printf '"status":"%s",' "$(json_escape "$status")" >> "$tmp_file"
  if [[ -n "$exit_code" ]]; then
    printf '"exit_code":%s,' "$exit_code" >> "$tmp_file"
  else
    printf '"exit_code":null,' >> "$tmp_file"
  fi
  printf '"attempt":%s,' "$attempt" >> "$tmp_file"
  if [[ -n "$pid" ]]; then
    printf '"pid":%s,' "$pid" >> "$tmp_file"
  else
    printf '"pid":null,' >> "$tmp_file"
  fi
  if [[ -n "$child_pid" ]]; then
    printf '"child_pid":%s,' "$child_pid" >> "$tmp_file"
  else
    printf '"child_pid":null,' >> "$tmp_file"
  fi
  printf '"model":"%s",' "$(json_escape "$model")" >> "$tmp_file"
  printf '"thread_id":"%s",' "$(json_escape "$thread_id")" >> "$tmp_file"
  printf '"started_at":"%s",' "$(json_escape "$started_at")" >> "$tmp_file"
  printf '"finished_at":"%s",' "$(json_escape "$finished_at")" >> "$tmp_file"
  printf '"result":"%s",' "$(json_escape "$result_path")" >> "$tmp_file"
  printf '"events":"%s",' "$(json_escape "$events_path")" >> "$tmp_file"
  printf '"stderr":"%s"' "$(json_escape "$stderr_path")" >> "$tmp_file"
  printf '}\n' >> "$tmp_file"
  mv "$tmp_file" "$status_file"
}

effective_task_status() {
  local status_file="$1"
  local raw_status pid child_pid sup_pid="" log_dir
  raw_status="$(read_json_str "$status_file" status)"
  if [[ "$raw_status" == "running" ]]; then
    pid="$(read_json_int "$status_file" pid)"
    child_pid="$(read_json_int "$status_file" child_pid)"
    log_dir="$(dirname "$status_file")"
    if [[ -f "$log_dir/supervisor.pid" ]]; then
      sup_pid="$(cat "$log_dir/supervisor.pid" 2>/dev/null || true)"
    fi
    if is_pid_alive "$sup_pid" || is_pid_alive "$pid" || is_pid_alive "$child_pid"; then
      printf 'running'
    else
      printf 'stale'
    fi
  else
    printf '%s' "${raw_status:-unknown}"
  fi
}

count_live_workers() {
  local logs_base="$RUN_ROOT/logs" count=0 f eff
  [[ -d "$logs_base" ]] || { printf '0'; return 0; }
  for f in "$logs_base"/*/status.json; do
    [[ -f "$f" ]] || continue
    eff="$(effective_task_status "$f")"
    if [[ "$eff" == "running" ]]; then
      count=$((count + 1))
    fi
  done
  printf '%d' "$count"
}

enforce_concurrency_cap() {
  local max_workers="${MAX_CONCURRENT_WORKERS:-4}" live
  validate_nonneg_int "MAX_CONCURRENT_WORKERS" "$max_workers"
  if [[ "$max_workers" -gt 0 ]]; then
    live="$(count_live_workers)"
    if [[ "$live" -ge "$max_workers" ]]; then
      printf 'ERROR: concurrency limit reached (%d/%d live workers). Wait, run --cancel <task_id>, or raise MAX_CONCURRENT_WORKERS.\n' "$live" "$max_workers" >&2
      exit 4
    fi
  fi
}

build_codex_extra_flags() {
  CODEX_EXTRA_FLAGS=()
  if [[ -n "${CODEX_REASONING_EFFORT:-}" ]]; then
    CODEX_EXTRA_FLAGS+=(-c "model_reasoning_effort=${CODEX_REASONING_EFFORT}")
  fi
  if [[ -n "${CODEX_DISABLE_MCPS:-}" ]]; then
    local _mcps _mcp
    IFS=',' read -r -a _mcps <<< "$CODEX_DISABLE_MCPS"
    for _mcp in "${_mcps[@]}"; do
      _mcp="${_mcp#"${_mcp%%[![:space:]]*}"}"
      _mcp="${_mcp%"${_mcp##*[![:space:]]}"}"
      [[ -n "$_mcp" ]] && CODEX_EXTRA_FLAGS+=(-c "mcp_servers.${_mcp}.enabled=false")
    done
  fi
}

graceful_kill_pid() {
  local target_pid="$1" grace_secs="${2:-10}" waited=0
  is_pid_alive "$target_pid" || return 0
  kill -TERM "$target_pid" 2>/dev/null || true
  while (( waited < grace_secs )); do
    is_pid_alive "$target_pid" || return 0
    sleep 1
    waited=$((waited + 1))
  done
  if is_pid_alive "$target_pid"; then
    kill -KILL "$target_pid" 2>/dev/null || true
  fi
}

cmd_status() {
  [[ $# -eq 1 ]] || usage_error "--status requires <task_id>"
  local task_id="$1"
  validate_task_id "$task_id"
  resolve_repo_context
  local status_file="$RUN_ROOT/logs/$task_id/status.json"
  if [[ ! -f "$status_file" ]]; then
    printf 'ERROR: task not found: %s (expected %s)\n' "$task_id" "$status_file" >&2
    exit 1
  fi
  local raw_status eff_status
  raw_status="$(read_json_str "$status_file" status)"
  eff_status="$(effective_task_status "$status_file")"
  if [[ "$raw_status" == "running" && "$eff_status" == "stale" ]]; then
    sed 's/"status":"running"/"status":"stale"/' "$status_file"
  else
    cat "$status_file"
  fi
}

cmd_list() {
  local json_mode=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --json) json_mode=true ;;
      *) usage_error "unknown option for --list: $1" ;;
    esac
    shift
  done
  resolve_repo_context
  local logs_base="$RUN_ROOT/logs"
  local f tid worker mode attempt eff pid model thread_id started_at finished_at exit_code
  local first=true

  if [[ "$json_mode" == true ]]; then
    printf '{"run_root":"%s","tasks":[' "$(json_escape "$RUN_ROOT")"
  else
    printf '%-22s %-10s %-8s %-7s %-10s %-8s %-14s %s\n' \
      "TASK_ID" "WORKER" "MODE" "ATTEMPT" "STATUS" "PID" "MODEL" "THREAD_ID"
  fi

  if [[ -d "$logs_base" ]]; then
    for f in "$logs_base"/*/status.json; do
      [[ -f "$f" ]] || continue
      tid="$(read_json_str "$f" task_id)"
      worker="$(read_json_str "$f" worker)"
      mode="$(read_json_str "$f" mode)"
      attempt="$(read_json_int "$f" attempt)"
      eff="$(effective_task_status "$f")"
      pid="$(read_json_int "$f" pid)"
      model="$(read_json_str "$f" model)"
      thread_id="$(read_json_str "$f" thread_id)"
      started_at="$(read_json_str "$f" started_at)"
      finished_at="$(read_json_str "$f" finished_at)"
      exit_code="$(read_json_int "$f" exit_code)"
      attempt="${attempt:-1}"

      if [[ "$json_mode" == true ]]; then
        [[ "$first" == true ]] && first=false || printf ','
        printf '{"task_id":"%s","worker":"%s","mode":"%s","attempt":%s,"status":"%s","exit_code":%s,"pid":%s,"model":"%s","thread_id":"%s","started_at":"%s","finished_at":"%s"}' \
          "$(json_escape "$tid")" \
          "$(json_escape "$worker")" \
          "$(json_escape "$mode")" \
          "$attempt" \
          "$(json_escape "$eff")" \
          "${exit_code:-null}" \
          "${pid:-null}" \
          "$(json_escape "$model")" \
          "$(json_escape "$thread_id")" \
          "$(json_escape "$started_at")" \
          "$(json_escape "$finished_at")"
      else
        printf '%-22s %-10s %-8s %-7s %-10s %-8s %-14s %s\n' \
          "$tid" "$worker" "$mode" "$attempt" "$eff" "${pid:--}" "${model:-default}" "${thread_id:--}"
      fi
    done
  fi

  if [[ "$json_mode" == true ]]; then
    printf ']}\n'
  fi
}

cmd_logs() {
  [[ $# -ge 1 ]] || usage_error "--logs requires <task_id>"
  local task_id="$1"
  shift
  validate_task_id "$task_id"
  local tail_n=40 target="result"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --tail)
        [[ $# -ge 2 ]] || usage_error "--tail requires a number"
        tail_n="$2"
        validate_nonneg_int "--tail" "$tail_n"
        shift 2
        ;;
      --events) target="events"; shift ;;
      --stderr) target="stderr"; shift ;;
      *) usage_error "unknown option for --logs: $1" ;;
    esac
  done

  resolve_repo_context
  local log_dir="$RUN_ROOT/logs/$task_id"
  local status_file="$log_dir/status.json"
  if [[ ! -f "$status_file" ]]; then
    printf 'ERROR: task not found: %s\n' "$task_id" >&2
    exit 1
  fi

  local file_to_show=""
  case "$target" in
    result) file_to_show="$log_dir/result.md" ;;
    events) file_to_show="$log_dir/events.jsonl" ;;
    stderr) file_to_show="$log_dir/stderr.log" ;;
  esac

  printf '=== task=%s status=%s attempt=%s (%s) ===\n' \
    "$task_id" "$(effective_task_status "$status_file")" "$(read_json_int "$status_file" attempt)" "$file_to_show"
  if [[ ! -f "$file_to_show" || ! -s "$file_to_show" ]]; then
    printf '(empty)\n'
  elif [[ "$tail_n" -eq 0 ]]; then
    cat "$file_to_show"
  else
    tail -n "$tail_n" "$file_to_show"
  fi
}

cmd_cancel() {
  [[ $# -eq 1 ]] || usage_error "--cancel requires <task_id>"
  local task_id="$1"
  validate_task_id "$task_id"
  resolve_repo_context

  local log_dir="$RUN_ROOT/logs/$task_id"
  local status_file="$log_dir/status.json"
  if [[ ! -f "$status_file" ]]; then
    printf 'ERROR: task not found: %s\n' "$task_id" >&2
    exit 1
  fi

  local eff pid child_pid sup_pid=""
  eff="$(effective_task_status "$status_file")"
  pid="$(read_json_int "$status_file" pid)"
  child_pid="$(read_json_int "$status_file" child_pid)"
  if [[ -z "$child_pid" && -f "$log_dir/child.pid" ]]; then
    child_pid="$(cat "$log_dir/child.pid" 2>/dev/null || true)"
  fi
  if [[ -f "$log_dir/supervisor.pid" ]]; then
    sup_pid="$(cat "$log_dir/supervisor.pid" 2>/dev/null || true)"
  fi

  if [[ "$eff" != "running" ]]; then
    printf 'Task %s is not running (status=%s).\n' "$task_id" "$eff"
    return 0
  fi

  : > "$log_dir/.cancelled"
  if [[ -n "$child_pid" ]]; then
    graceful_kill_pid "$child_pid" 10
  fi
  if [[ -n "$sup_pid" && "$sup_pid" != "$child_pid" ]]; then
    graceful_kill_pid "$sup_pid" 5
  fi
  if [[ -n "$pid" && "$pid" != "$child_pid" && "$pid" != "$sup_pid" ]]; then
    graceful_kill_pid "$pid" 5
  fi

  # Ensure status.json reflects cancelled even if supervisor was SIGKILLed
  local cur_status
  cur_status="$(read_json_str "$status_file" status)"
  if [[ "$cur_status" == "running" ]]; then
    write_status_json \
      "$status_file" \
      "$task_id" \
      "$(read_json_str "$status_file" worker)" \
      "$(read_json_str "$status_file" mode)" \
      "$(read_json_str "$status_file" workdir)" \
      "cancelled" \
      "143" \
      "$(read_json_int "$status_file" attempt)" \
      "$pid" \
      "$child_pid" \
      "$(read_json_str "$status_file" model)" \
      "$(read_json_str "$status_file" thread_id)" \
      "$(read_json_str "$status_file" started_at)" \
      "$(now_utc)" \
      "$(read_json_str "$status_file" result)" \
      "$(read_json_str "$status_file" events)" \
      "$(read_json_str "$status_file" stderr)"
  fi
  printf '{"task_id":"%s","status":"cancelled","exit_code":143}\n' "$task_id"
}

cmd_cleanup() {
  [[ $# -ge 1 ]] || usage_error "--cleanup requires <task_id>"
  local task_id="$1"
  shift
  validate_task_id "$task_id"

  local delete_branch=false force_flag=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --delete-branch) delete_branch=true ;;
      --force) force_flag=true ;;
      *) usage_error "unknown option for --cleanup: $1" ;;
    esac
    shift
  done

  resolve_repo_context
  local log_dir="$RUN_ROOT/logs/$task_id"
  local status_file="$log_dir/status.json"
  local workdir="$RUN_ROOT/wt-$task_id"
  local branch="agent/$task_id"

  if [[ -f "$status_file" ]]; then
    local eff
    eff="$(effective_task_status "$status_file")"
    if [[ "$eff" == "running" && "$force_flag" != true ]]; then
      printf 'ERROR: task %s is still running; run --cancel %s first or pass --force.\n' "$task_id" "$task_id" >&2
      exit 1
    fi
    local saved_workdir saved_mode
    saved_workdir="$(read_json_str "$status_file" workdir)"
    saved_mode="$(read_json_str "$status_file" mode)"
    if [[ "$saved_mode" == "readonly" ]]; then
      printf 'Task %s ran in readonly mode (no worktree to remove).\n' "$task_id"
      return 0
    fi
    [[ -n "$saved_workdir" ]] && workdir="$saved_workdir"
  fi

  if [[ "$workdir" == "$REPO_ROOT" ]]; then
    printf 'ERROR: refusing to remove main repository root %s.\n' "$REPO_ROOT" >&2
    exit 1
  fi

  if [[ -e "$workdir" || -L "$workdir" ]]; then
    if [[ "$force_flag" == true ]]; then
      git -C "$REPO_ROOT" worktree remove --force "$workdir"
    else
      git -C "$REPO_ROOT" worktree remove "$workdir"
    fi
  fi
  git -C "$REPO_ROOT" worktree prune

  if [[ -e "$workdir" || -L "$workdir" ]]; then
    printf 'WARNING: worktree directory still exists at %s (sandbox restriction?). Remove it outside sandbox.\n' "$workdir" >&2
  fi

  if [[ "$delete_branch" == true ]] && git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/$branch"; then
    if [[ "$force_flag" == true ]]; then
      git -C "$REPO_ROOT" branch -D "$branch" >/dev/null
    else
      git -C "$REPO_ROOT" branch -d "$branch" >/dev/null
    fi
  fi

  printf '{"task_id":"%s","cleaned_workdir":"%s","branch_deleted":%s}\n' \
    "$task_id" "$(json_escape "$workdir")" "$delete_branch"
}

spawn_worker_process() {
  local is_resume="$1"
  local task_id="$2" worker="$3" mode="$4" workdir="$5"
  local prompt_abs="$6" attempt="$7" effective_model="$8" prev_thread_id="$9"

  local log_dir="$RUN_ROOT/logs/$task_id"
  mkdir -p "$log_dir"

  local round_out="$log_dir/result.r${attempt}.md"
  local round_events="$log_dir/events.r${attempt}.jsonl"
  local round_err="$log_dir/stderr.r${attempt}.log"
  local latest_out="$log_dir/result.md"
  local latest_events="$log_dir/events.jsonl"
  local latest_err="$log_dir/stderr.log"
  local status_file="$log_dir/status.json"
  local started_at
  started_at="$(now_utc)"

  local timeout_secs="${WORKER_TIMEOUT_SECONDS:-900}"
  validate_nonneg_int "WORKER_TIMEOUT_SECONDS" "$timeout_secs"

  rm -f "$log_dir/.cancelled" "$log_dir/.timed_out" "$log_dir/child.pid" "$log_dir/supervisor.pid"
  build_codex_extra_flags

  local result_target="$latest_out"
  if [[ "$worker" != "codex" && "$worker" != "codex-lite" ]]; then
    result_target="$latest_events"
  fi

  write_status_json \
    "$status_file" "$task_id" "$worker" "$mode" "$workdir" "running" \
    "" "$attempt" "" "" "$effective_model" "$prev_thread_id" \
    "$started_at" "" "$result_target" "$latest_events" "$latest_err"

  (
    cd "$workdir"
    set +e
    local rc=0 child_pid="" watchdog_pid="" final_status="failed" thread_id="$prev_thread_id"
    local sandbox_flag="workspace-write"
    [[ "$mode" == "readonly" ]] && sandbox_flag="read-only"

    local model_flags=()
    [[ -n "$effective_model" ]] && model_flags=(-m "$effective_model")

    case "$worker" in
      codex|codex-lite)
        if [[ "$is_resume" == true ]]; then
          codex exec resume \
            "$prev_thread_id" \
            -c approval_policy=never \
            -c "sandbox_mode=${sandbox_flag}" \
            ${model_flags[@]+"${model_flags[@]}"} \
            ${CODEX_EXTRA_FLAGS[@]+"${CODEX_EXTRA_FLAGS[@]}"} \
            --json -o "$round_out" - < "$prompt_abs" >"$round_events" 2>"$round_err" &
        else
          codex exec \
            --sandbox "$sandbox_flag" \
            -c approval_policy=never \
            ${model_flags[@]+"${model_flags[@]}"} \
            ${CODEX_EXTRA_FLAGS[@]+"${CODEX_EXTRA_FLAGS[@]}"} \
            --json -o "$round_out" - < "$prompt_abs" >"$round_events" 2>"$round_err" &
        fi
        child_pid=$!
        ;;
      deepseek)
        opencode run --model "${DEEPSEEK_MODEL:-deepseek/deepseek-v4-flash}" --format json < "$prompt_abs" >"$round_events" 2>"$round_err" &
        child_pid=$!
        ;;
      doubao)
        opencode run --model "${DOUBAO_MODEL:-volcengine/doubao-seed-code}" --format json < "$prompt_abs" >"$round_events" 2>"$round_err" &
        child_pid=$!
        ;;
      doubao-cli)
        doubao -p "$(cat "$prompt_abs")" --output-format stream-json >"$round_events" 2>"$round_err" &
        child_pid=$!
        ;;
      *)
        printf 'Unknown worker: %s\n' "$worker" >"$round_err"
        rc=2
        ;;
    esac

    if [[ -n "$child_pid" ]]; then
      printf '%s\n' "$child_pid" > "$log_dir/child.pid"
      write_status_json \
        "$status_file" "$task_id" "$worker" "$mode" "$workdir" "running" \
        "" "$attempt" "$child_pid" "$child_pid" "$effective_model" "$prev_thread_id" \
        "$started_at" "" "$result_target" "$latest_events" "$latest_err"

      if [[ "$timeout_secs" -gt 0 ]]; then
        (
          elapsed=0
          while (( elapsed < timeout_secs )); do
            kill -0 "$child_pid" 2>/dev/null || exit 0
            sleep 1
            elapsed=$((elapsed + 1))
          done
          if kill -0 "$child_pid" 2>/dev/null; then
            : > "$log_dir/.timed_out"
            kill -TERM "$child_pid" 2>/dev/null || true
            grace=0
            while (( grace < 10 )); do
              kill -0 "$child_pid" 2>/dev/null || exit 0
              sleep 1
              grace=$((grace + 1))
            done
            kill -KILL "$child_pid" 2>/dev/null || true
          fi
        ) </dev/null >/dev/null 2>&1 &
        watchdog_pid=$!
      fi

      wait "$child_pid"
      rc=$?

      if [[ -n "$watchdog_pid" ]]; then
        kill "$watchdog_pid" 2>/dev/null || true
        wait "$watchdog_pid" 2>/dev/null || true
      fi
    fi

    # Sync latest round artifacts to canonical filenames while preserving per-round archives
    [[ -f "$round_out" ]] && cp "$round_out" "$latest_out" || : > "$latest_out"
    [[ -f "$round_events" ]] && cp "$round_events" "$latest_events" || : > "$latest_events"
    [[ -f "$round_err" ]] && cp "$round_err" "$latest_err" || : > "$latest_err"

    local parsed_tid=""
    parsed_tid="$(extract_thread_id "$round_events")"
    [[ -n "$parsed_tid" ]] && thread_id="$parsed_tid"

    if [[ -f "$log_dir/.cancelled" ]]; then
      final_status="cancelled"
      rc=143
    elif [[ -f "$log_dir/.timed_out" ]]; then
      final_status="timed_out"
      rc=124
    else
      # Guard against Codex exit-code-0 silent/empty-output false positives
      if [[ "$rc" -eq 0 && ("$worker" == "codex" || "$worker" == "codex-lite") ]]; then
        if grep -qE '"type"[[:space:]]*:[[:space:]]*"turn\.failed"' "$round_events" \
          || ! grep -qE '"type"[[:space:]]*:[[:space:]]*"turn\.completed"' "$round_events" \
          || [[ ! -s "$round_out" ]]; then
          rc=10
        fi
      fi
      if [[ "$rc" -eq 0 ]]; then
        final_status="completed"
      else
        final_status="failed"
      fi
    fi

    write_status_json \
      "$status_file" "$task_id" "$worker" "$mode" "$workdir" "$final_status" \
      "$rc" "$attempt" "$child_pid" "$child_pid" "$effective_model" "$thread_id" \
      "$started_at" "$(now_utc)" "$result_target" "$latest_events" "$latest_err"
  ) </dev/null >/dev/null 2>&1 &

  local bg_pid=$!
  printf '%s\n' "$bg_pid" > "$log_dir/supervisor.pid"
  printf '{"task_id":"%s","worker":"%s","mode":"%s","attempt":%d,"pid":%d,"workdir":"%s","status_file":"%s","log_dir":"%s"}\n' \
    "$(json_escape "$task_id")" \
    "$(json_escape "$worker")" \
    "$(json_escape "$mode")" \
    "$attempt" \
    "$bg_pid" \
    "$(json_escape "$workdir")" \
    "$(json_escape "$status_file")" \
    "$(json_escape "$log_dir")"
}

cmd_resume() {
  [[ $# -ge 2 ]] || usage_error "--resume requires <task_id> <prompt_file> [--model <MODEL>] [--force]"
  local task_id="$1" prompt_file="$2"
  shift 2
  validate_task_id "$task_id"

  local override_model="" force_flag=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --model)
        [[ $# -ge 2 ]] || usage_error "--model requires a model name"
        override_model="$2"
        shift 2
        ;;
      --force) force_flag=true; shift ;;
      *) usage_error "unknown option for --resume: $1" ;;
    esac
  done

  if [[ ! -f "$prompt_file" || ! -r "$prompt_file" ]]; then
    printf 'ERROR: prompt file not readable: %s\n' "$prompt_file" >&2
    exit 2
  fi
  local prompt_dir prompt_abs
  prompt_dir="$(cd "$(dirname "$prompt_file")" && pwd)"
  prompt_abs="$prompt_dir/$(basename "$prompt_file")"

  resolve_repo_context
  local log_dir="$RUN_ROOT/logs/$task_id"
  local status_file="$log_dir/status.json"
  if [[ ! -f "$status_file" ]]; then
    printf 'ERROR: cannot resume unknown task: %s\n' "$task_id" >&2
    exit 1
  fi

  local eff worker mode workdir thread_id prev_attempt prev_model
  eff="$(effective_task_status "$status_file")"
  if [[ "$eff" == "running" ]]; then
    printf 'ERROR: task %s is still running.\n' "$task_id" >&2
    exit 1
  fi

  worker="$(read_json_str "$status_file" worker)"
  mode="$(read_json_str "$status_file" mode)"
  workdir="$(read_json_str "$status_file" workdir)"
  thread_id="$(read_json_str "$status_file" thread_id)"
  prev_attempt="$(read_json_int "$status_file" attempt)"
  prev_model="$(read_json_str "$status_file" model)"
  prev_attempt="${prev_attempt:-1}"

  if [[ "$worker" != "codex" && "$worker" != "codex-lite" ]]; then
    printf 'ERROR: --resume is supported only for codex/codex-lite tasks (got "%s").\n' "$worker" >&2
    exit 1
  fi
  if [[ -z "$thread_id" ]]; then
    printf 'ERROR: no thread_id recorded for task %s; cannot resume.\n' "$task_id" >&2
    exit 1
  fi
  if [[ ! -d "$workdir" ]]; then
    printf 'ERROR: workdir no longer exists: %s\n' "$workdir" >&2
    exit 1
  fi

  local max_retries="${WORKER_MAX_RETRIES:-2}"
  validate_nonneg_int "WORKER_MAX_RETRIES" "$max_retries"
  local max_attempts=$((1 + max_retries))
  local next_attempt=$((prev_attempt + 1))

  if [[ "$next_attempt" -gt "$max_attempts" && "$force_flag" != true ]]; then
    printf 'ERROR: retry cap reached for %s (attempt %d > max %d = 1 initial + %d retries). Escalate or pass --force for manual follow-up.\n' \
      "$task_id" "$next_attempt" "$max_attempts" "$max_retries" >&2
    exit 3
  fi

  enforce_concurrency_cap

  local effective_model="$prev_model"
  [[ -n "$override_model" ]] && effective_model="$override_model"

  spawn_worker_process true "$task_id" "$worker" "$mode" "$workdir" "$prompt_abs" "$next_attempt" "$effective_model" "$thread_id"
}

cmd_dispatch() {
  [[ $# -ge 3 && $# -le 4 ]] || usage_error "dispatch requires <task_id> <worker> <prompt_file> [readonly|write]"
  local task_id="$1" worker="$2" prompt_file="$3" mode="${4:-write}"
  validate_task_id "$task_id"

  case "$worker" in
    codex|codex-lite|deepseek|doubao|doubao-cli) ;;
    *) usage_error "unknown worker '$worker' (expected codex|codex-lite|deepseek|doubao|doubao-cli)" ;;
  esac

  if [[ "$mode" != "readonly" && "$mode" != "write" ]]; then
    usage_error "invalid mode '$mode' (expected 'readonly' or 'write')"
  fi

  if [[ ! -f "$prompt_file" || ! -r "$prompt_file" ]]; then
    printf 'ERROR: prompt file not readable: %s\n' "$prompt_file" >&2
    exit 2
  fi

  local prompt_dir prompt_abs
  prompt_dir="$(cd "$(dirname "$prompt_file")" && pwd)"
  prompt_abs="$prompt_dir/$(basename "$prompt_file")"

  resolve_repo_context
  enforce_concurrency_cap

  local workdir="$REPO_ROOT"
  if [[ "$mode" == "write" ]]; then
    workdir="$RUN_ROOT/wt-$task_id"
    local branch="agent/$task_id"
    if [[ -e "$workdir" || -L "$workdir" ]]; then
      printf 'ERROR: worktree path already exists: %s\n' "$workdir" >&2
      exit 1
    fi
    mkdir -p "$RUN_ROOT"
    git -C "$REPO_ROOT" worktree add -b "$branch" "$workdir" HEAD >/dev/null
  fi

  local effective_model=""
  case "$worker" in
    codex) effective_model="${CODEX_MODEL:-}" ;;
    codex-lite) effective_model="${CODEX_LITE_MODEL:-gpt-6-luna}" ;;
    deepseek) effective_model="${DEEPSEEK_MODEL:-deepseek/deepseek-v4-flash}" ;;
    doubao) effective_model="${DOUBAO_MODEL:-volcengine/doubao-seed-code}" ;;
    doubao-cli) effective_model="doubao-cli" ;;
  esac

  spawn_worker_process false "$task_id" "$worker" "$mode" "$workdir" "$prompt_abs" 1 "$effective_model" ""
}

# --- Main entrypoint ---
[[ $# -ge 1 ]] || usage_error "missing arguments"

case "$1" in
  -h|--help)
    usage
    exit 0
    ;;
  --run-root)
    [[ $# -eq 1 ]] || usage_error "--run-root takes no extra arguments"
    resolve_repo_context
    printf '%s\n' "$RUN_ROOT"
    ;;
  --status)
    shift
    cmd_status "$@"
    ;;
  --list)
    shift
    cmd_list "$@"
    ;;
  --logs)
    shift
    cmd_logs "$@"
    ;;
  --cancel)
    shift
    cmd_cancel "$@"
    ;;
  --cleanup)
    shift
    cmd_cleanup "$@"
    ;;
  --resume)
    shift
    cmd_resume "$@"
    ;;
  --*)
    usage_error "unknown option: $1"
    ;;
  *)
    cmd_dispatch "$@"
    ;;
esac
