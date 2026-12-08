"""Check Lean 4 (+ Mathlib) from Jupyter cells, via the Lean REPL.

    %load_ext lean_magic

    %%lean
    theorem two_add_two : 2 + 2 = 4 := by norm_num

Each %%lean cell is checked in the environment left by the last cell that had no
errors, so definitions and theorems carry over. The first cell starts the REPL and
runs `import Mathlib` once (several seconds); later cells take as long as Lean needs.

    %lean #check Nat.Prime          one-line form
    %%lean --fresh                  check against the bare header, ignoring earlier cells
    %lean_restart                   restart the REPL (also happens after an interrupt)

A cell that begins with `import` lines replaces the header for itself and later cells.
A `sorry` prints the goal it stands for, which is the quickest way to develop a proof.
Cells with errors fail like any other failing cell, so "Run all" stops there.

Settings (environment variables): LEAN_REPL (REPL binary), LEAN_PROJECT (directory
whose .lean-path holds the Mathlib search path), LEAN_HEADER (default "import Mathlib").
"""

import json
import os
import re
import subprocess
import tempfile
import time

from IPython.core.magic import Magics, line_cell_magic, line_magic, magics_class

REPL = os.environ.get("LEAN_REPL", "/opt/lean/repl/.lake/build/bin/repl")
PROJECT = os.environ.get("LEAN_PROJECT", "/opt/lean/lab")
HEADER = os.environ.get("LEAN_HEADER", "import Mathlib")

_RED, _YEL, _GRN, _DIM, _OFF = "\033[31m", "\033[33m", "\033[32m", "\033[2m", "\033[0m"
_IMPORT = re.compile(r"^\s*import\s", re.MULTILINE)


class LeanError(Exception):
    """Raised when Lean reports errors; shown without a Python traceback."""

    def _render_traceback_(self):
        return [f"{_RED}LeanError: {self}{_OFF}"]


class _Repl:
    def __init__(self):
        env = dict(os.environ)
        path_file = os.path.join(PROJECT, ".lean-path")
        if os.path.exists(path_file):
            with open(path_file) as f:
                extra = f.read().strip()
            env["LEAN_PATH"] = extra + (":" + env["LEAN_PATH"] if env.get("LEAN_PATH") else "")
        self.log = tempfile.NamedTemporaryFile("w+", prefix="lean-repl-", suffix=".log", delete=False)
        self.proc = subprocess.Popen(
            [REPL], cwd=PROJECT if os.path.isdir(PROJECT) else None, env=env, text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.log, bufsize=1,
        )
        self.base_env = None   # environment after the header
        self.env = None        # environment after the last error-free cell
        if HEADER.strip():
            print(f"{_DIM}Starting Lean and running `{HEADER}` (once per kernel)...{_OFF}", flush=True)
            t = time.time()
            reply = self.send({"cmd": HEADER})
            errors = [m for m in reply.get("messages", []) if m["severity"] == "error"]
            if errors:
                self.close()
                raise LeanError("header failed: " + "; ".join(m["data"] for m in errors))
            self.base_env = self.env = reply["env"]
            print(f"{_DIM}...ready in {time.time() - t:.1f}s{_OFF}", flush=True)

    def send(self, request):
        self.proc.stdin.write(json.dumps(request) + "\n\n")
        self.proc.stdin.flush()
        lines = []
        while True:
            line = self.proc.stdout.readline()
            if not line:  # EOF: the REPL died
                self.log.seek(0)
                raise RuntimeError("Lean REPL exited:\n" + self.log.read()[-3000:])
            if line.strip():
                lines.append(line)
            elif lines:
                return json.loads("".join(lines))

    def close(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()


@magics_class
class LeanMagics(Magics):
    _repl = None

    def _get_repl(self):
        if self._repl is None or self._repl.proc.poll() is not None:
            LeanMagics._repl = _Repl()
        return self._repl

    @line_magic
    def lean_restart(self, line=""):
        """Restart the Lean REPL."""
        if self._repl is not None:
            self._repl.close()
        LeanMagics._repl = None
        print("Lean REPL stopped; the next %%lean cell starts a fresh one.")

    @line_cell_magic
    def lean(self, line, cell=None):
        """Check Lean code. Cell form: %%lean [--fresh]. Line form: %lean <command>."""
        fresh = cell is not None and line.strip() == "--fresh"
        code = cell if cell is not None else line
        repl = self._get_repl()
        request = {"cmd": code}
        new_header = bool(_IMPORT.match(code.lstrip("\n")))
        base = repl.base_env if fresh else repl.env
        if not new_header and base is not None:
            request["env"] = base
        t = time.time()
        try:
            reply = repl.send(request)
        except KeyboardInterrupt:
            repl.close()
            LeanMagics._repl = None
            print(f"{_YEL}Interrupted; the Lean REPL was stopped and will restart on the next cell.{_OFF}")
            raise
        if "message" in reply and "env" not in reply:     # REPL-level failure
            raise LeanError(reply["message"])

        messages = reply.get("messages", [])
        errors = [m for m in messages if m["severity"] == "error"]
        colors = {"error": _RED, "warning": _YEL, "info": ""}
        for m in messages:
            pos = f"{m['pos']['line']}:{m['pos']['column']}"
            if m["severity"] == "info":
                print(f"{_DIM}{pos}{_OFF}  {m['data']}")
            else:
                print(f"{colors[m['severity']]}{pos} {m['severity']}:{_OFF} {m['data']}")
        for s in reply.get("sorries", []):
            print(f"{_YEL}goal at {s['pos']['line']}:{s['pos']['column']} (sorry):{_OFF}\n{s['goal']}")

        elapsed = f"{_DIM}({time.time() - t:.1f}s){_OFF}"
        if errors:
            raise LeanError(f"{len(errors)} error(s); later cells still see the environment from before this cell")
        if new_header:
            repl.base_env = reply["env"]
        if not fresh:
            repl.env = reply["env"]
        if reply.get("sorries"):
            print(f"{_YEL}Checked, with {len(reply['sorries'])} sorry left to fill.{_OFF} {elapsed}")
        else:
            print(f"{_GRN}✓ Lean accepts this cell.{_OFF} {elapsed}")


def load_ipython_extension(ipython):
    ipython.register_magics(LeanMagics)


def unload_ipython_extension(ipython):
    if LeanMagics._repl is not None:
        LeanMagics._repl.close()
        LeanMagics._repl = None
