#!/usr/bin/env python3
# Love Journal - a private journal + blog + real-time interaction platform for couples.
# Copyright (C) 2026 Love Journal Contributors
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published
# by the Free Software Foundation, version 3 of the License.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""Self-check for the updater sidecar — runs on any host, needs no docker.

这个脚本是 updater 的回归门槛（设计文档 §10）。它检查的是"这个进程能不能被越权
驱动"，而不是它能不能真的部署：

1. argv 白名单：两个动作 → 固定 argv；其它动作、非法版本号一律拒绝。
2. 鉴权：除无内容的 /healthz 外，缺令牌/错令牌的请求全部 401，且不产生任何子进程。
   处理链内部异常只回一个干净 500，traceback 只进容器日志。
3. 单飞：已有任务时 POST 直接 409；fork 之前失败（如日志打不开）必须归还单飞位。
4. 启动守卫：令牌过短、REPO_DIR 里没有 deploy.sh 时拒绝启动。
5. 重启对账：上次遗留的 running 记录会被改判 aborted（否则后台会永远显示"进行中"）。
6. 端到端（有 bash 才跑）：用桩 deploy.sh 走一遍 fork → 日志 → 终态。
7. 状态卷抖动：写状态失败不能弄死监控线程（它是唯一会归还单飞位的地方），终态写不进
   盘时也要按 task_id 可查并在卷恢复后自动补写。

用法（仓库根目录）：
    python tools/updater/selfcheck.py
退出码非 0 即表示有不通过项，可直接放进 CI。
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import types
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

# Windows 控制台默认是 GBK，中文与符号会直接抛 UnicodeEncodeError；自检输出统一 UTF-8。
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")

import updater  # noqa: E402  （就在同目录，必须先把目录加进 sys.path）

TOKEN = "self-check-token-0123456789abcdef"
FAILURES: list[str] = []
CHECKS = 0


def check(label: str, condition: bool, detail: str = "") -> None:
    global CHECKS
    CHECKS += 1
    if condition:
        print(f"  ok   {label}")
    else:
        FAILURES.append(label)
        print(f"  FAIL {label} {detail}")


def request(
    base: str,
    method: str,
    path: str,
    *,
    token: str | None = TOKEN,
    body: dict | None = None,
) -> tuple[int, dict]:
    """Return (status, json) — HTTP error responses are results, not exceptions."""
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if data:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            payload = json.loads(resp.read().decode("utf-8") or "{}")
            return resp.status, payload
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", "replace")
        try:
            payload = json.loads(raw or "{}")
        except ValueError:
            payload = {"raw": raw[:200]}
        return exc.code, payload


def make_stub_repo(path: Path) -> Path:
    """桩仓库：updater 要求 REPO_DIR 下存在 deploy.sh，单飞与端到端两项都依赖它。

    桩脚本只打印两行再正常退出——它替代的是真实 deploy.sh 的"跑很久、可能失败"，
    验证的是 updater 的 fork/日志/终态与拒并发，而不是部署本身。
    """
    path.mkdir(parents=True, exist_ok=True)
    (path / "deploy.sh").write_text(
        "#!/usr/bin/env bash\n"
        'echo "step one"\n'
        'echo "step two"\n'
        "exit 0\n",
        encoding="utf-8",
    )
    return path


def bash_works() -> bool:
    """真要有个 POSIX bash 才算数：Windows 上的 bash.exe 可能只是 WSL 安装提示桩。"""
    if not shutil.which("bash"):
        return False
    try:
        probe = subprocess.run(
            ["bash", "-c", "printf ok"], capture_output=True, text=True, timeout=20
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return probe.returncode == 0 and "ok" in (probe.stdout or "")


def test_argv_whitelist() -> None:
    print("[1] argv 白名单")
    check(
        "apply → 固定 argv（含 --update --tag）",
        updater.build_command("apply", "1.0.5")
        == ["bash", "./deploy.sh", "--update", "--tag", "1.0.5"],
    )
    check(
        "redeploy → 固定 argv（--no-pull）",
        updater.build_command("redeploy", "") == ["bash", "./deploy.sh", "--no-pull"],
    )
    for bad_action in ("exec", "rm", "", "APPLY"):
        try:
            updater.build_command(bad_action, "1.0.5")
            check(f"拒绝未知动作 {bad_action!r}", False, "(竟然接受了)")
        except updater.Rejected as exc:
            check(f"拒绝未知动作 {bad_action!r}", exc.status_code == 400)
    for bad_version in (
        "",
        "1.0; rm -rf /",
        "1.0 && id",
        "../etc/passwd",
        "1.0\nrm",
        "v1.0.5",  # 前缀 v 已在入口剥离，这里必须已经是裸版本
        "a1.0",
        "1.0`id`",
        "1.0$(id)",
        "1.0.5+build.9",  # 合法 semver，但 docker tag 不允许 +，而版本号同时是镜像标签
        "1" * 60,
    ):
        try:
            updater.build_command("apply", bad_version)
            check(f"拒绝非法版本 {bad_version!r}", False, "(竟然接受了)")
        except updater.Rejected as exc:
            check(f"拒绝非法版本 {bad_version!r}", exc.status_code == 400)
    for good in ("1.0.5", "1.0.4-beta.5", "1.0.4-rc.1"):
        try:
            check(f"接受合法版本 {good!r}", updater.build_command("apply", good)[-1] == good)
        except updater.Rejected as exc:
            check(f"接受合法版本 {good!r}", False, str(exc))


def test_http_surface(workspace: Path) -> None:
    print("[2] HTTP 面：鉴权与输入校验")
    updater.TOKEN = TOKEN
    updater.REPO_DIR = workspace
    updater.STATE_DIR = workspace / "state"
    updater.STATE_DIR.mkdir(parents=True, exist_ok=True)
    updater._ACTIVE = None

    server = ThreadingHTTPServer(("127.0.0.1", 0), updater.Handler)
    base = f"http://127.0.0.1:{server.server_port}"
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        status, payload = request(base, "GET", "/healthz", token=None)
        check("/healthz 免鉴权可用", status == 200 and payload.get("ok") is True, str(payload))
        check(
            "/healthz 不泄露版本与路径",
            set(payload) == {"ok"},
            f"字段={sorted(payload)}",
        )
        for token in (None, "", "wrong-token-0123456789"):
            status, _ = request(base, "GET", "/v1/tasks/upd-20270101-120000-abcdef", token=token)
            check(f"缺/错令牌的 GET → 401（token={token!r}）", status == 401, f"实际 {status}")
            status, _ = request(
                base,
                "POST",
                "/v1/tasks",
                token=token,
                body={"task_id": "upd-20270101-120000-abcdef", "action": "redeploy"},
            )
            check(f"缺/错令牌的 POST → 401（token={token!r}）", status == 401, f"实际 {status}")
        # 未鉴权的 POST 绝不能留下任务记录（即"没有偷偷执行"的凭据）
        check(
            "未授权 POST 未产生任何任务状态",
            not list(updater.STATE_DIR.glob("*.json")),
            str(list(updater.STATE_DIR.glob("*.json"))),
        )
        status, _ = request(base, "GET", "/v1/tasks/../etc/passwd", token=TOKEN)
        check("非法任务 id → 400", status == 400, f"实际 {status}")
        status, _ = request(base, "GET", "/v1/tasks/upd-20270101-120000-abcdef", token=TOKEN)
        check("未知任务 → 404", status == 404, f"实际 {status}")
        status, _ = request(base, "GET", "/v1/secrets", token=TOKEN)
        check("未定义路径 → 404", status == 404, f"实际 {status}")
        status, payload = request(
            base, "POST", "/v1/tasks", token=TOKEN, body={"task_id": "short", "action": "redeploy"}
        )
        check("过短任务 id → 400", status == 400, f"{status} {payload}")
        status, payload = request(
            base,
            "POST",
            "/v1/tasks",
            token=TOKEN,
            body={"task_id": "upd-20270101-120000-abcdef", "action": "exec"},
        )
        check("未知动作 → 400 且不落状态", status == 400 and not list(updater.STATE_DIR.glob("*.json")), f"{status} {payload}")
        # 处理链内部炸掉时：对外只给一个干净的 500，traceback 只进容器日志。
        # （同时验证错误日志真的写出去了——早先这里调用的是不存在的 log_exception，
        # 结果异常既没日志也没响应。）
        logged: list[str] = []
        original_read_state = updater._read_state
        original_log_error = updater.Handler.log_error
        updater.Handler.log_error = lambda self, fmt="", *a: logged.append(fmt % a)

        def _boom(_task_id: str) -> dict | None:
            raise RuntimeError("simulated internal failure")

        updater._read_state = _boom
        try:
            status, payload = request(
                base, "GET", "/v1/tasks/upd-20270101-120000-abcdef", token=TOKEN
            )
        finally:
            updater._read_state = original_read_state
            updater.Handler.log_error = original_log_error
        joined = " ".join(logged)
        check(
            "内部异常 → JSON 500 且响应体不含细节",
            status == 500 and set(payload) == {"detail"} and payload.get("detail") == "internal error",
            f"{status} {payload}",
        )
        check(
            "内部异常的 traceback 记进服务端日志",
            "simulated internal failure" in joined and "Traceback" in joined,
            joined[:160],
        )
    finally:
        server.shutdown()
        server.server_close()


def test_single_flight(workspace: Path) -> None:
    print("[3] 单飞锁")
    updater.REPO_DIR = make_stub_repo(workspace / "repo-lock")
    updater.STATE_DIR = workspace / "state-lock"
    updater.STATE_DIR.mkdir(parents=True, exist_ok=True)
    updater._ACTIVE = {"task_id": "upd-20270101-111111-aaaaaa"}
    server = ThreadingHTTPServer(("127.0.0.1", 0), updater.Handler)
    base = f"http://127.0.0.1:{server.server_port}"
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        status, payload = request(
            base,
            "POST",
            "/v1/tasks",
            body={"task_id": "upd-20270101-120000-abcdef", "action": "redeploy"},
        )
        check("已有任务在跑 → 409", status == 409, f"{status} {payload}")
        check("409 时未覆盖既有记录", not list(updater.STATE_DIR.glob("*.json")))
    finally:
        updater._ACTIVE = None
        server.shutdown()
        server.server_close()


def test_startup_failure_releases_slot(workspace: Path) -> None:
    """打开日志文件失败同样要归还单飞位，否则整个 updater 会永久 409。

    这里用"把日志路径做成一个目录"逼出 OSError，从而不必依赖真实部署：fork 之前
    的任何一步失败都必须把状态改成 failed 并清空 _ACTIVE。
    """
    print("[3b] 启动失败必须释放单飞位")
    updater.REPO_DIR = make_stub_repo(workspace / "repo-startfail")
    state = workspace / "state-startfail"
    state.mkdir(parents=True, exist_ok=True)
    updater.STATE_DIR = state
    updater._ACTIVE = None
    task_id = "upd-20270101-121212-dddddd"
    (state / f"{task_id}.log").mkdir()  # open("ab") 因此必然失败
    try:
        updater._start(task_id, "redeploy", "")
        check("日志无法打开时 _start 抛 Rejected", False, "(竟然返回成功)")
    except updater.Rejected as exc:
        check("日志无法打开时 _start 抛 Rejected(500)", exc.status_code == 500, str(exc))
    check("启动失败后单飞位已释放", updater._ACTIVE is None, str(updater._ACTIVE))
    record = updater._read_state(task_id) or {}
    check(
        "启动失败写成终态 failed（不是永远 running）",
        record.get("state") == "failed",
        str(record),
    )
    updater._ACTIVE = None


def test_reconcile(workspace: Path) -> None:
    print("[4] 重启对账")
    updater.STATE_DIR = workspace / "state-reconcile"
    updater.STATE_DIR.mkdir(parents=True, exist_ok=True)
    state_dir = updater.STATE_DIR
    stale = {
        "task_id": "upd-20270101-101010-bbbbbb",
        "state": "running",
        "action": "apply",
        "target_version": "1.0.5",
    }
    (state_dir / "upd-20270101-101010-bbbbbb.json").write_text(
        json.dumps(stale), encoding="utf-8"
    )
    updater._reconcile_leftovers()
    after = json.loads((state_dir / "upd-20270101-101010-bbbbbb.json").read_text("utf-8"))
    check("遗留 running → 改判 aborted", after.get("state") == "aborted", str(after))
    (state_dir / "upd-20270101-101010-bbbbbb.json").unlink()


def test_startup_guards(workspace: Path) -> None:
    print("[5] 启动守卫")
    env = dict(os.environ, UPDATER_TOKEN="too-short", UPDATER_PORT="0")
    proc = subprocess.run(
        [sys.executable, str(HERE / "updater.py")],
        capture_output=True,
        text=True,
        timeout=30,
        env=env,
    )
    check("令牌过短 → 拒绝启动", proc.returncode == 1 and "UPDATER_TOKEN" in proc.stderr, proc.stderr[:200])

    empty_repo = workspace / "empty-repo"
    empty_repo.mkdir(exist_ok=True)
    env = dict(os.environ, UPDATER_TOKEN=TOKEN, REPO_DIR=str(empty_repo), UPDATER_PORT="0")
    proc = subprocess.run(
        [sys.executable, str(HERE / "updater.py")],
        capture_output=True,
        text=True,
        timeout=30,
        env=env,
    )
    check(
        "REPO_DIR 没有 deploy.sh → 拒绝启动",
        proc.returncode == 1 and "deploy.sh" in proc.stderr,
        proc.stderr[:200],
    )


def test_end_to_end(workspace: Path) -> None:
    print("[6] 端到端（fork → 日志 → 终态 → 释放单飞）")
    repo = make_stub_repo(workspace / "repo-e2e")
    updater.REPO_DIR = repo
    updater.STATE_DIR = workspace / "state-e2e"
    updater.STATE_DIR.mkdir(parents=True, exist_ok=True)
    updater._ACTIVE = None

    original_build_command = updater.build_command
    if not bash_works():
        # Windows 上的 bash.exe 经常只是 WSL 安装提示桩（见 bash_works）。真 bash
        # 不可用时改用当前解释器当"桩部署脚本"：跑的是同一套 fork/日志/终态/单飞
        # 状态机，验证的从来不是部署本身。
        print("     note 本机无可用 POSIX bash，改用 python 桩命令跑同一状态机")

        def _stub_command(action: str, target_version: str) -> list[str]:
            return [sys.executable, "-c", "print('step one\\nstep two')"]

        updater.build_command = _stub_command
    try:
        task_id = "upd-20270101-130000-cccccc"
        record = updater._start(task_id, "apply", "1.0.5")
        check("_start 立即返回 running（202 语义）", record["state"] == "running")
        deadline = time.time() + 60
        final: dict = {}
        while time.time() < deadline:
            final = updater._read_state(task_id) or {}
            if final.get("state") in ("succeeded", "failed"):
                break
            time.sleep(0.2)
        check("任务走到终态 succeeded", final.get("state") == "succeeded", str(final))
        # 与监控线程同步：拿到状态锁意味着它的终态写入与释放单飞位都已结束，否则下面
        # 两项会读到"文件已是终态、_ACTIVE 还没清"的中间态而偶发误判。
        with updater._STATE_LOCK:
            pass
        check("退出码为 0", final.get("exit_code") == 0, str(final.get("exit_code")))
        tail = updater._tail(task_id)
        check("日志尾部抓到部署脚本输出", tail[-2:] == ["step one", "step two"], str(tail))
        check(
            "命令记录里没有 shell 元字符",
            "&&" not in final.get("command", "") and "$" not in final.get("command", ""),
        )
        check("任务结束后释放单飞位", updater._ACTIVE is None)
    finally:
        updater.build_command = original_build_command


def test_monitor_survives_state_write_error(workspace: Path) -> None:
    """状态卷临时写不进去时，监控线程必须活到终态并归还单飞位。

    _monitor 是唯一会清空 _ACTIVE 的线程（重启对账只在容器启动时跑一次）。如果轮询
    中的某次写状态抛异常就让它退出——只读卷、磁盘满、卷被别的容器占着——部署其实还
    在跑、也会自己跑完，但之后每一次升级请求都会拿到 409，直到 sidecar 重启。这里把
    前两次写状态强制失败，要求任务仍然走到 succeeded、单飞位仍然被释放，且失败被
    记到 sidecar 自己的输出里（容器日志能看到）。
    """
    print("[6b] 状态写入失败不能弄死监控线程")
    updater.REPO_DIR = make_stub_repo(workspace / "repo-monitorfail")
    updater.STATE_DIR = workspace / "state-monitorfail"
    updater.STATE_DIR.mkdir(parents=True, exist_ok=True)
    updater._ACTIVE = None

    task_id = "upd-20270101-140000-eeeeee"
    record = {
        "task_id": task_id,
        "action": "apply",
        "target_version": "1.0.5",
        "state": "running",
        "started_at": time.time(),
        "started_at_iso": updater._now_iso(),
        "updated_at": updater._now_iso(),
        "exit_code": None,
        "message": "starting",
        "command": "bash ./deploy.sh --update --tag 1.0.5",
    }
    updater._ACTIVE = {"task_id": task_id}

    real_write = updater._write_state
    failing = {"left": 2}

    def _flaky_write(pending: dict) -> None:
        if failing["left"] > 0:
            failing["left"] -= 1
            raise OSError("simulated read-only state volume")
        real_write(pending)

    class _FakeProc:
        """两次「还在跑」再退出码 0：逼出两轮轮询写入 + 一次终态写入。"""

        def __init__(self) -> None:
            self.polls: list[int | None] = [None, None, 0]
            self.returncode: int | None = None

        def poll(self) -> int | None:
            value = self.polls.pop(0) if self.polls else None
            self.returncode = value
            return value

    # 换掉 updater 命名空间里的 time（不是全局 time 模块）：轮询间隔 5 秒 × 2 轮
    # 会让自检白等 10 秒，而这里要验证的是异常处理，不是 sleep。
    real_time = updater.time
    updater.time = types.SimpleNamespace(
        sleep=lambda _seconds: None,
        time=time.time,
        strftime=time.strftime,
        gmtime=time.gmtime,
    )
    updater._write_state = _flaky_write
    captured = io.StringIO()
    try:
        with contextlib.redirect_stdout(captured):
            updater._monitor(_FakeProc(), record)  # type: ignore[arg-type]
    finally:
        updater._write_state = real_write
        updater.time = real_time

    check(
        "写状态确实失败过（否则这条用例什么都没测）",
        failing["left"] == 0,
        f"剩余失败配额 {failing['left']}",
    )
    final = updater._read_state(task_id) or {}
    check(
        "两次写失败后监控线程仍走完终态 succeeded",
        final.get("state") == "succeeded" and final.get("exit_code") == 0,
        str(final),
    )
    check("监控线程结束后释放单飞位", updater._ACTIVE is None, str(updater._ACTIVE))
    check(
        "写失败记进 sidecar 自身输出（容器日志可见）",
        "state write failed" in captured.getvalue(),
        captured.getvalue()[:160],
    )
    updater._ACTIVE = None


def test_terminal_write_failure_keeps_state(workspace: Path) -> None:
    """终态写不进状态卷时，任务必须仍可查、并在卷恢复后自动补写。

    此时单飞位已经释放，但磁盘上那条记录还停在 running：后台会一直显示「进行中」，
    管理员既不能再升级也不能重建，只能重启 sidecar 等下一次启动对账把它改判 aborted。
    所以写失败的终态要留在进程内按 task_id 可查，并安排重试落盘。

    两条补写路径分开验，否则等于什么都没测：
    ① 卷一直坏时，读取只能靠进程内那份兜底，且读取的补写同样失败——队列不能被骗空；
    ② 卷恢复后，由后台重试线程自己落盘，**中途不做任何读取**，才算「自动补写」。
    """
    print("[6c] 终态写失败仍可查询，卷恢复后由后台线程补写")
    updater.REPO_DIR = make_stub_repo(workspace / "repo-terminalfail")
    state = workspace / "state-terminalfail"
    state.mkdir(parents=True, exist_ok=True)
    updater.STATE_DIR = state
    updater._ACTIVE = None
    updater._PENDING_TERMINAL.clear()

    task_id = "upd-20270101-150000-ffffff"
    disk = state / f"{task_id}.json"
    record = {
        "task_id": task_id,
        "action": "redeploy",
        "target_version": "",
        "state": "running",
        "started_at": time.time(),
        "started_at_iso": updater._now_iso(),
        "updated_at": updater._now_iso(),
        "exit_code": None,
        "message": "starting",
        "command": "bash ./deploy.sh --no-pull",
    }
    updater._ACTIVE = {"task_id": task_id}

    real_write = updater._write_state
    real_retry_seconds = updater.PENDING_RETRY_SECONDS
    # 后台重试默认 15 秒一次，测试等不起：压到 0.2 秒才能在不读取的前提下等到它自己补写。
    # 这里不能把 time.sleep 打成空函数，否则重试线程会瞬间耗尽退避次数、真的放弃落盘。
    updater.PENDING_RETRY_SECONDS = 0.2
    broken = {"on": True}

    def _maybe_broken(pending: dict) -> None:
        if broken["on"]:
            raise OSError("simulated full state volume")
        real_write(pending)

    class _ProcExitsNow:
        """poll() 立刻返回退出码 0：只走终态那一次写入，不掺入周期性写入。"""

        def __init__(self) -> None:
            self.returncode: int | None = None

        def poll(self) -> int | None:
            self.returncode = 0
            return 0

    def _wait_until(predicate, timeout: float = 8.0) -> bool:
        """等后台重试线程走到某一步；超时即视为该路径没有生效。"""
        deadline = time.time() + timeout
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(0.05)
        return predicate()

    updater._write_state = _maybe_broken
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            updater._monitor(_ProcExitsNow(), record)  # type: ignore[arg-type]

        check(
            "终态写失败进入按 task_id 的待落盘队列",
            task_id in updater._PENDING_TERMINAL,
            str(sorted(updater._PENDING_TERMINAL)),
        )
        answered = updater._read_state(task_id) or {}
        check(
            "写失败后按 task_id 仍读到终态 succeeded（不是 running）",
            answered.get("state") == "succeeded" and answered.get("exit_code") == 0,
            str(answered),
        )
        check("写失败不影响归还单飞位", updater._ACTIVE is None, str(updater._ACTIVE))

        # 卷还是不可写：读取顺带的补写也会失败，此时若队列被清空就是丢数据。
        check(
            "卷仍不可写时读取不会误清待落盘队列",
            task_id in updater._PENDING_TERMINAL and not disk.exists(),
            f"pending={sorted(updater._PENDING_TERMINAL)} disk={disk.exists()}",
        )

        # 卷恢复：只等后台线程，不调用 _read_state，证明补写不依赖有人来查。
        broken["on"] = False
        with contextlib.redirect_stdout(io.StringIO()):
            persisted = _wait_until(lambda: disk.is_file())
            disk_record = {}
            if persisted:
                try:
                    disk_record = json.loads(disk.read_text("utf-8"))
                except (OSError, ValueError):
                    disk_record = {}
            cleared = _wait_until(lambda: task_id not in updater._PENDING_TERMINAL)

        check("卷恢复后无需读取，后台重试线程自行补写落盘", persisted, f"disk={disk.exists()}")
        check(
            "补写落盘的是终态而非遗留 running",
            disk_record.get("state") == "succeeded" and disk_record.get("exit_code") == 0,
            str(disk_record),
        )
        check(
            "补写成功后清掉待落盘队列",
            cleared,
            f"pending={sorted(updater._PENDING_TERMINAL)}",
        )
        after_recovery = updater._read_state(task_id) or {}
        check(
            "补写后读取落到磁盘记录，仍是同一终态",
            after_recovery.get("state") == "succeeded" and after_recovery.get("exit_code") == 0,
            str(after_recovery),
        )
    finally:
        # 全局函数一律在此还原，且早于任何后续用例；重试线程靠队列清空自行退出。
        updater._write_state = real_write
        updater.PENDING_RETRY_SECONDS = real_retry_seconds
        updater._PENDING_TERMINAL.clear()
        updater._ACTIVE = None


def main() -> int:
    workspace = Path(tempfile.mkdtemp(prefix="love-updater-selfcheck-"))
    try:
        test_argv_whitelist()
        test_http_surface(workspace)
        test_single_flight(workspace)
        test_startup_failure_releases_slot(workspace)
        test_reconcile(workspace)
        test_startup_guards(workspace)
        test_end_to_end(workspace)
        test_monitor_survives_state_write_error(workspace)
        test_terminal_write_failure_keeps_state(workspace)
    finally:
        shutil.rmtree(workspace, ignore_errors=True)

    if FAILURES:
        print(f"\n❌ {len(FAILURES)}/{CHECKS} 项未通过：")
        for label in FAILURES:
            print(f"   - {label}")
        return 1
    print(f"\n✅ updater 自检通过（{CHECKS} 项）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
