#!/usr/bin/env python3
"""Automated test suite for skills/multi-agent-lead/scripts/{check_env.sh,dispatch_worker.sh}.

Runs purely locally using stub CLIs inside temporary directories (no network or LLM calls).
"""

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO_ROOT / "skills" / "multi-agent-lead" / "scripts"
CHECK_ENV = SCRIPTS_DIR / "check_env.sh"
DISPATCH = SCRIPTS_DIR / "dispatch_worker.sh"
BASH = "/bin/bash" if Path("/bin/bash").exists() else shutil.which("bash")


def run(cmd, *, cwd, env=None, check=False):
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        env=env,
        capture_output=True,
        text=True,
        check=check,
    )


def wait_for_status(dispatch_script, task_id, *, cwd, env, timeout=15.0):
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        res = run([BASH, str(dispatch_script), "--status", task_id], cwd=cwd, env=env)
        if res.returncode == 0 and res.stdout.strip():
            data = json.loads(res.stdout)
            last = data
            if data["status"] != "running":
                return data
        time.sleep(0.2)
    raise AssertionError(f"Timed out waiting for task {task_id}; last status={last}")


def test_syntax_and_permissions():
    for script in (CHECK_ENV, DISPATCH):
        assert script.is_file(), f"Missing {script}"
        assert os.access(script, os.X_OK), f"Not executable: {script}"
        res = run([BASH, "-n", str(script)], cwd=REPO_ROOT)
        assert res.returncode == 0, f"Syntax error in {script}: {res.stderr}"
    print("[OK] syntax and executable permissions")


def test_check_env():
    real_git = shutil.which("git")
    assert real_git

    with tempfile.TemporaryDirectory(prefix="agy-check-env-test-") as tmp:
        base = Path(tmp).resolve()
        repo = base / "repo 空间"
        nested = repo / "src" / "sub"
        stubs = base / "bin"
        nested.mkdir(parents=True)
        stubs.mkdir()

        run([real_git, "init", "-q", "-b", "main"], cwd=repo, check=True)
        run([real_git, "config", "core.repositoryformatversion", "0"], cwd=repo, check=True)

        # Stub codex & agy
        (stubs / "agy").write_text("#!/bin/bash\necho 'agy 1.5.29'\n")
        (stubs / "agy").chmod(0o755)
        (stubs / "codex").write_text(
            "#!/bin/bash\n"
            "if [[ \"$*\" == \"--version\" ]]; then echo \"${STUB_CODEX_VER:-codex-cli 0.177.1}\"; exit 0; fi\n"
            "if [[ \"$*\" == \"login status\" ]]; then echo 'secret-leak-check'; echo 'err-leak' >&2; exit \"${STUB_AUTH_RC:-0}\"; fi\n"
            "exit 1\n"
        )
        (stubs / "codex").chmod(0o755)

        env = dict(os.environ, PATH=f"{stubs}:{os.environ.get('PATH', '')}")

        # 1. Missing AGENTS.md -> WARN by default (exit 0), FAIL with --require-agents-md (exit 1)
        res = run([BASH, str(CHECK_ENV), "--json"], cwd=nested, env=env)
        assert res.returncode == 0, res
        data = json.loads(res.stdout)
        by_id = {c["id"]: c for c in data["checks"]}
        assert by_id["git_checkout"]["status"] == "PASS", data
        assert by_id["git_compat"]["status"] == "PASS", data
        assert by_id["agents_md"]["status"] == "WARN", data

        res_req = run([BASH, str(CHECK_ENV), "--json", "--require-agents-md", "--repo", str(repo)], cwd=base, env=env)
        assert res_req.returncode == 1, res_req
        by_id = {c["id"]: c for c in json.loads(res_req.stdout)["checks"]}
        assert by_id["agents_md"]["status"] == "FAIL", by_id

        # 2. Valid AGENTS.md (150 lines, no trailing newline) -> PASS
        (repo / "AGENTS.md").write_bytes(b"\n" * 149 + b"x")
        res_ok = run([BASH, str(CHECK_ENV), "--json", "--check-auth"], cwd=nested, env=env)
        assert res_ok.returncode == 0, res_ok
        assert "secret-leak-check" not in res_ok.stdout and "err-leak" not in res_ok.stderr
        data_ok = json.loads(res_ok.stdout)
        assert data_ok["auth_checked"] is True
        by_id = {c["id"]: c for c in data_ok["checks"]}
        assert all(c["status"] == "PASS" for c in by_id.values()), by_id
        assert by_id["agents_md"]["line_count"] == 150

        # 3. 151 lines without trailing newline -> FAIL
        (repo / "AGENTS.md").write_bytes(b"\n" * 150 + b"x")
        res_151 = run([BASH, str(CHECK_ENV), "--json"], cwd=repo, env=env)
        assert res_151.returncode == 1
        assert {c["id"]: c for c in json.loads(res_151.stdout)["checks"]}["agents_md"]["status"] == "FAIL"

        # 4. 32769 bytes -> FAIL
        (repo / "AGENTS.md").write_bytes(b"a" * 32769)
        res_big = run([BASH, str(CHECK_ENV), "--json"], cwd=repo, env=env)
        assert res_big.returncode == 1
        assert {c["id"]: c for c in json.loads(res_big.stdout)["checks"]}["agents_md"]["status"] == "FAIL"
        (repo / "AGENTS.md").write_text("# OK\n")

        # 5. Codex prerelease threshold 0.174.0-rc.1 -> WARN (exit 1 under --strict)
        res_pre = run(
            [BASH, str(CHECK_ENV), "--json", "--strict"],
            cwd=repo,
            env=dict(env, STUB_CODEX_VER="codex-cli 0.174.0-rc.1"),
        )
        assert res_pre.returncode == 1
        assert {c["id"]: c for c in json.loads(res_pre.stdout)["checks"]}["codex"]["status"] == "WARN"

        # 6. extensions.worktreeConfig = false -> FAIL
        cfg = repo / ".git" / "config"
        orig_cfg = cfg.read_text()
        cfg.write_text(orig_cfg + "\n[extensions]\n\tworktreeConfig = false\n")
        res_wtc = run([BASH, str(CHECK_ENV), "--json"], cwd=repo, env=env)
        assert res_wtc.returncode == 1
        assert {c["id"]: c for c in json.loads(res_wtc.stdout)["checks"]}["git_compat"]["status"] == "FAIL"
        cfg.write_text(orig_cfg)

        # 7. --help -> 0, bogus arg -> 2
        assert run([BASH, str(CHECK_ENV), "--help"], cwd=repo, env=env).returncode == 0
        assert run([BASH, str(CHECK_ENV), "--bogus"], cwd=repo, env=env).returncode == 2

    print("[OK] check_env.sh tests passed")


def test_dispatch_worker():
    real_git = shutil.which("git")
    assert real_git

    with tempfile.TemporaryDirectory(prefix="agy-dispatch-test-") as tmp:
        base = Path(tmp).resolve()
        repo = base / "demo-project"
        runs_dir = base / "custom-runs"
        stubs = base / "bin"
        prompts = base / "prompts"
        for d in (repo, stubs, prompts):
            d.mkdir(parents=True)

        run([real_git, "init", "-q", "-b", "main"], cwd=repo, check=True)
        run([real_git, "config", "user.email", "test@example.com"], cwd=repo, check=True)
        run([real_git, "config", "user.name", "Test User"], cwd=repo, check=True)
        (repo / "README.md").write_text("# Demo\n")
        run([real_git, "add", "README.md"], cwd=repo, check=True)
        run([real_git, "commit", "-q", "-m", "init"], cwd=repo, check=True)

        args_log = base / "codex_args.log"
        # Smart stub codex supporting exec, exec resume, sleep mode, and fake-success mode
        (stubs / "codex").write_text(
            "#!/bin/bash\n"
            "printf '%s\\n' \"$*\" >> \"$STUB_ARGS_LOG\"\n"
            "out_file=''\n"
            "args=(\"$@\")\n"
            "for ((i=0; i<${#args[@]}; i++)); do\n"
            "  if [[ \"${args[$i]}\" == '-o' ]]; then out_file=\"${args[$((i+1))]}\"; fi\n"
            "done\n"
            "prompt_text=$(cat)\n"
            "if [[ \"$prompt_text\" == *SLEEP_FOREVER* ]]; then\n"
            "  trap 'exit 143' TERM\n"
            "  echo '{\"type\":\"thread.started\",\"thread_id\":\"tid-sleep-001\"}'\n"
            "  while true; do sleep 1; done\n"
            "fi\n"
            "if [[ \"$prompt_text\" == *FAKE_SUCCESS* ]]; then\n"
            "  echo '{\"type\":\"thread.started\",\"thread_id\":\"tid-fake-001\"}'\n"
            "  : > \"$out_file\"\n"
            "  exit 0\n"
            "fi\n"
            "if [[ \"$1\" == 'exec' && \"$2\" == 'resume' ]]; then\n"
            "  tid=\"$3\"\n"
            "  echo \"{\\\"type\\\":\\\"thread.started\\\",\\\"thread_id\\\":\\\"$tid\\\"}\"\n"
            "  printf 'resumed:%s\\n' \"$prompt_text\" > \"$out_file\"\n"
            "  echo '{\"type\":\"turn.completed\"}'\n"
            "  exit 0\n"
            "fi\n"
            "echo '{\"type\":\"thread.started\",\"thread_id\":\"01999999-aaaa-bbbb-cccc-111111111111\"}'\n"
            "if [[ \"$prompt_text\" == *CREATE_FILE* ]]; then\n"
            "  echo 'hello' > WORKER_OUTPUT.txt\n"
            "fi\n"
            "printf 'done:%s\\n' \"$prompt_text\" > \"$out_file\"\n"
            "echo '{\"type\":\"turn.completed\"}'\n"
            "exit 0\n"
        )
        (stubs / "codex").chmod(0o755)

        env = dict(
            os.environ,
            PATH=f"{stubs}:{os.environ.get('PATH', '')}",
            AGY_AGENT_RUNS_DIR=str(runs_dir),
            STUB_ARGS_LOG=str(args_log),
            CODEX_REASONING_EFFORT="high",
            CODEX_DISABLE_MCPS="my_mcp",
        )

        # 1. --run-root & --help
        rr = run([BASH, str(DISPATCH), "--run-root"], cwd=repo, env=env, check=True)
        assert rr.stdout.strip() == str(runs_dir), rr.stdout
        assert run([BASH, str(DISPATCH), "--help"], cwd=repo, env=env).returncode == 0

        # 2. Write dispatch + worktree isolation + env forwarding
        p1 = prompts / "p1.md"
        p1.write_text("CREATE_FILE")
        d1 = run([BASH, str(DISPATCH), "t-write", "codex-lite", str(p1), "write"], cwd=repo, env=env, check=True)
        handle = json.loads(d1.stdout)
        assert handle["attempt"] == 1
        st = wait_for_status(DISPATCH, "t-write", cwd=repo, env=env)
        assert st["status"] == "completed" and st["exit_code"] == 0, st
        assert st["thread_id"] == "01999999-aaaa-bbbb-cccc-111111111111", st
        assert st["model"] == "gpt-6-luna", st
        wt = Path(st["workdir"])
        assert (wt / "WORKER_OUTPUT.txt").read_text().strip() == "hello"
        assert not (repo / "WORKER_OUTPUT.txt").exists()
        assert (runs_dir / "logs" / "t-write" / "result.r1.md").is_file()
        logged = args_log.read_text()
        assert "model_reasoning_effort=high" in logged
        assert "mcp_servers.my_mcp.enabled=false" in logged

        # 3. --resume (attempt 2 with model escalation, attempt 3, then cap at attempt 4 unless --force)
        p_fix = prompts / "fix.md"
        p_fix.write_text("FIX_ROUND")
        r2 = run([BASH, str(DISPATCH), "--resume", "t-write", str(p_fix), "--model", "gpt-6.2-sol"], cwd=repo, env=env, check=True)
        assert json.loads(r2.stdout)["attempt"] == 2
        st2 = wait_for_status(DISPATCH, "t-write", cwd=repo, env=env)
        assert st2["status"] == "completed" and st2["attempt"] == 2 and st2["model"] == "gpt-6.2-sol", st2
        assert (runs_dir / "logs" / "t-write" / "result.r2.md").read_text().startswith("resumed:")
        assert "exec resume 01999999-aaaa-bbbb-cccc-111111111111" in args_log.read_text()

        # Attempt 3 (retry 2 of 2) succeeds
        run([BASH, str(DISPATCH), "--resume", "t-write", str(p_fix)], cwd=repo, env=env, check=True)
        st3 = wait_for_status(DISPATCH, "t-write", cwd=repo, env=env)
        assert st3["attempt"] == 3 and st3["status"] == "completed"

        # Attempt 4 exceeds WORKER_MAX_RETRIES=2 -> exit 3
        r4_fail = run([BASH, str(DISPATCH), "--resume", "t-write", str(p_fix)], cwd=repo, env=env)
        assert r4_fail.returncode == 3, r4_fail

        # Attempt 4 with --force succeeds
        run([BASH, str(DISPATCH), "--resume", "t-write", str(p_fix), "--force"], cwd=repo, env=env, check=True)
        st4 = wait_for_status(DISPATCH, "t-write", cwd=repo, env=env)
        assert st4["attempt"] == 4 and st4["status"] == "completed"

        # 4. --logs & --list --json
        logs_res = run([BASH, str(DISPATCH), "--logs", "t-write"], cwd=repo, env=env, check=True)
        assert "resumed:FIX_ROUND" in logs_res.stdout
        list_res = run([BASH, str(DISPATCH), "--list", "--json"], cwd=repo, env=env, check=True)
        list_data = json.loads(list_res.stdout)
        assert any(t["task_id"] == "t-write" and t["status"] == "completed" for t in list_data["tasks"])

        # 5. False-positive exit 0 guard -> exit_code 10, status failed
        p_fake = prompts / "fake.md"
        p_fake.write_text("FAKE_SUCCESS")
        run([BASH, str(DISPATCH), "t-fake", "codex", str(p_fake), "readonly"], cwd=repo, env=env, check=True)
        st_fake = wait_for_status(DISPATCH, "t-fake", cwd=repo, env=env)
        assert st_fake["status"] == "failed" and st_fake["exit_code"] == 10, st_fake

        # 6. Watchdog timeout (WORKER_TIMEOUT_SECONDS=2) -> status timed_out, exit_code 124
        p_sleep = prompts / "sleep.md"
        p_sleep.write_text("SLEEP_FOREVER")
        env_to = dict(env, WORKER_TIMEOUT_SECONDS="2")
        run([BASH, str(DISPATCH), "t-timeout", "codex", str(p_sleep), "readonly"], cwd=repo, env=env_to, check=True)
        st_to = wait_for_status(DISPATCH, "t-timeout", cwd=repo, env=env_to, timeout=15.0)
        assert st_to["status"] == "timed_out" and st_to["exit_code"] == 124, st_to

        # 7. Concurrency cap (MAX_CONCURRENT_WORKERS=1) + --cancel -> status cancelled, exit_code 143
        env_cap = dict(env, WORKER_TIMEOUT_SECONDS="60", MAX_CONCURRENT_WORKERS="1")
        run([BASH, str(DISPATCH), "t-cancel", "codex", str(p_sleep), "readonly"], cwd=repo, env=env_cap, check=True)
        time.sleep(0.5)
        cap_hit = run([BASH, str(DISPATCH), "t-blocked", "codex", str(p1), "readonly"], cwd=repo, env=env_cap)
        assert cap_hit.returncode == 4, cap_hit
        cancel_res = run([BASH, str(DISPATCH), "--cancel", "t-cancel"], cwd=repo, env=env_cap, check=True)
        assert json.loads(cancel_res.stdout)["status"] == "cancelled"
        st_can = wait_for_status(DISPATCH, "t-cancel", cwd=repo, env=env_cap)
        assert st_can["status"] == "cancelled" and st_can["exit_code"] == 143, st_can

        # 8. Stale PID detection in --status and --list
        stale_dir = runs_dir / "logs" / "t-stale"
        stale_dir.mkdir(parents=True)
        (stale_dir / "status.json").write_text(
            '{"task_id":"t-stale","worker":"codex","mode":"readonly","workdir":"/tmp",'
            '"status":"running","exit_code":null,"attempt":1,"pid":999999,"child_pid":999999,'
            '"model":"","thread_id":"","started_at":"2026-12-11T00:00:00Z","finished_at":"",'
            '"result":"","events":"","stderr":""}\n'
        )
        st_stale = json.loads(run([BASH, str(DISPATCH), "--status", "t-stale"], cwd=repo, env=env, check=True).stdout)
        assert st_stale["status"] == "stale", st_stale

        # 9. --cleanup --delete-branch --force removes worktree and branch
        cl = run([BASH, str(DISPATCH), "--cleanup", "t-write", "--delete-branch", "--force"], cwd=repo, env=env, check=True)
        assert json.loads(cl.stdout)["branch_deleted"] is True
        assert not wt.exists()
        br = run([real_git, "branch", "--list", "agent/t-write"], cwd=repo, check=True)
        assert br.stdout.strip() == ""

    print("[OK] dispatch_worker.sh tests passed")


if __name__ == "__main__":
    test_syntax_and_permissions()
    test_check_env()
    test_dispatch_worker()
    print("ALL TESTS PASSED")
