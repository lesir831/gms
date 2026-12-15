#!/usr/bin/env python3
"""Exercise interactive CLI paths on a real PTY with an isolated home and no live desktop."""
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

cli = Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/gms-cli").absolute()


def check_reports():
    """Verify output destination, not just the process environment, controls color."""
    def report(args, *, color=True, stderr=False, status=0, extra=None, width=80):
        master, slave = pty.openpty()
        try:
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 34, width, 0, 0))
            with subprocess.Popen([cli, *args], env={**env, **(extra or {})},
                                  stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE if stderr else slave,
                                  stderr=slave if stderr else subprocess.PIPE) as process:
                # Read concurrently. A full PTY buffer blocks writes before wait() can return.
                data = b""
                deadline = time.monotonic() + 6
                while True:
                    if time.monotonic() >= deadline:
                        process.kill()
                        raise TimeoutError(args)
                    if select.select([master], [], [], .03)[0]:
                        data += os.read(master, 8192)
                    elif process.poll() is not None:
                        break
                out, err = process.communicate()
                assert process.returncode == status, (args, process.returncode)
                assert not (out if stderr else err), "Wrong output channel"
        finally:
            os.close(slave)
            os.close(master)
        assert (b"\x1b[" in data) == color, args
        return re.sub(r"\x1b\[[0-9;]*m", "", data.decode())

    assert "桌面任务" in report(["--help"])
    assert "参数" in report(["acquire", "--help"], width=42)
    assert "--watch-pid" in report(["help", "acquire"], extra={"NO_COLOR": "1"}, color=False)
    assert "智能体 Skill" in report(["skill", "list"], extra={"TERM": "dumb"}, color=False)
    assert "ERR_DAEMON_UNAVAILABLE" in report(["status"], stderr=True, status=1)
    assert "ERR_INVALID_TTL" in report(["acquire", "--ttl", "4"], stderr=True, status=2)
    assert "服务离线" in report(["doctor"], status=1)
    for args, code in [(["doctor"], 1), (["status"], 1), (["--help"], 0), (["skill", "list"], 0)]:
        text = report([*args, "-format", "json"], status=code, color=False)
        assert len(text.splitlines()) == 1
        payload = json.loads(text)
        assert "\x1b" not in str(payload.get("help", ""))
    result = subprocess.run([cli, "status"], env=env, capture_output=True, timeout=5)
    assert result.returncode == 1 and b"ERR_DAEMON_UNAVAILABLE" in result.stderr
    assert not result.stdout and b"\x1b" not in result.stderr
    output = subprocess.check_output([cli, "skill", "list"], env=env)
    assert b"\x1b" not in output and b"[GMS]" in output
    print("CLI checks passed · color, stderr, redirect, NO_COLOR, TERM=dumb, single-line JSON")


def exercise(args, steps, size=(24, 80), executable=cli, code=0, hidden=()):
    pid, fd = pty.fork()
    if not pid:
        fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", *size, 0, 0))
        os.execve(executable, [str(executable), *args], env)
    transcript = b""
    pending = b""
    done = False
    try:
        for target, keys in steps:
            deadline = time.monotonic() + 5
            while target.encode() not in pending:
                if time.monotonic() > deadline:
                    raise RuntimeError("Timed out waiting for " + target)
                if select.select([fd], [], [], .1)[0]:
                    chunk = os.read(fd, 8192)
                    assert chunk, "Unexpected EOF waiting for " + target
                    pending += chunk
                    transcript += chunk
            pending = b""
            if keys:
                assert not termios.tcgetattr(fd)[3] & termios.ECHO, "Terminal echo enabled"
                os.write(fd, keys.encode())
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            child, result = os.waitpid(pid, os.WNOHANG)
            if child:
                done = True
                assert os.waitstatus_to_exitcode(result) == code, result
                break
            if select.select([fd], [], [], .02)[0]:
                try:
                    transcript += os.read(fd, 8192)
                except OSError:
                    pass
        assert done, "Command did not exit"
        assert termios.tcgetattr(fd)[3] & termios.ECHO, "Terminal echo was not restored"
        for word in hidden:
            assert word.encode() not in transcript, "Hidden text was echoed"
    finally:
        if not done:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        os.close(fd)


with tempfile.TemporaryDirectory(prefix="gms-pty-", dir="/tmp") as home:
    env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, TERM="xterm-256color",
               GMS_SOCKET=home + "/offline.sock")
    env.pop("NO_COLOR", None)
    check_reports()
    targets = json.loads(subprocess.check_output([cli, "skill", "list", "-format", "json"], env=env))
    assert all(Path(i["path"]).is_relative_to(home) for i in targets["skills"])
    exercise(["password"], [("等待输入", "dummy-input"), ("••••", "\x15"), ("等待输入", "\x1b"),
                            ("密码未更改", "")], hidden=["dummy-input"])
    exercise([], [("共享桌面", "4\r"), ("等待输入", "dummy-input"), ("••••", "\x03"),
                  ("共享桌面", "q")], hidden=["dummy-input"])
    exercise(["setup"], [("共享桌面", "\x1b[B"), ("允许 GMS", "\x1b")], (13, 42))
    codex = Path(home) / ".codex/skills/remote-mac-gui"
    for action, label in (("install", "安装"), ("uninstall", "移除")):
        exercise(["skill", action], [("Codex", "2\r"), ("保留当前设置", "\x1b[B\r"),
                                    (label + "完成", "\r")])
        assert (codex / "SKILL.md").exists() == (action == "install")
        if action == "install":
            assert "gms-cli -format json" in (codex / "scripts/with-mac-gui.sh").read_text()
    exercise(["service"], [("后台服务", "q")])
    exercise(["uninstall"], [("保留当前设置", "\r")])
    print("PTY checks passed · masking, cancel, restoration, navigation, narrow display, Skill install/remove")
