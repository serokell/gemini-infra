#!/usr/bin/env python3
"""Run the built Alzirr provider against synthetic responses in private namespaces.

Usage: python3 tests/signal-provision-provider.py <Alzirr system store path>
Requires Linux with unprivileged user and mount namespaces, jq and coreutils.
"""

import json
import os
from pathlib import Path
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile

OLD = "a1" * 32
NEW = "b2" * 32
AUTH = "fixture-vault-authentication-token"
SECRET_ID = "fixture-secret-id"
ROLE_ID = "fixture-role-id"
RAW_MARKER = "fixture-raw-vault-response"
TOKEN = Path("/run/secrets/signal-provision-api/token")
KV_PATH = "passwords/data/chatfusion/signal-provision"


def response(data):
    return json.dumps({"data": {"data": data}, "request_id": RAW_MARKER})


def fake_command(command, args):
    case = os.environ["FIXTURE_CASE"]
    trace = Path(os.environ["FIXTURE_TRACE"])
    if command != "sleep" and case != "write_failure":
        with trace.open("a") as out:
            print(command, *args[:1], file=out)
    if command == "vault":
        # Any unsanitized Vault diagnostics would disclose these markers.
        print(AUTH, SECRET_ID, NEW, RAW_MARKER, file=sys.stderr)
        if args == ["write", "-format=json", "auth/approle/login", "-"]:
            assert json.load(sys.stdin) == {"role_id": ROLE_ID, "secret_id": SECRET_ID}
            assert "VAULT_TOKEN" not in os.environ
            if case == "login_failure" or (
                case == "retry_success" and trace.read_text().count("vault write\n") == 1
            ):
                return 2
            if case == "invalid_login_response":
                print(json.dumps({"auth": {"client_token": None}}))
                return 0
            print(json.dumps({"auth": {"client_token": AUTH}, "request_id": RAW_MARKER}))
            return 0
        assert args == ["read", "-format=json", KV_PATH], args
        assert os.environ["VAULT_TOKEN"] == AUTH
        assert "VAULT_SECRET_ID" not in os.environ
        if case == "read_failure":
            # A nonzero Vault exit must win even if it emits a valid JSON body.
            print(response({"token": NEW}))
            return 2
        fields = {
            "missing": {},
            "null": {"token": None},
            "non_string": {"token": 10},
            "boolean": {"token": True},
            "empty": {"token": ""},
            "short": {"token": NEW[:-1]},
            "long": {"token": NEW + "a"},
            "non_hex": {"token": "g" + NEW[1:]},
            "uppercase": {"token": NEW.upper()},
            "embedded_space": {"token": NEW[:31] + " " + NEW[32:]},
            "embedded_newline": {"token": NEW[:31] + "\n" + NEW[32:]},
            "final_newline": {"token": NEW + "\n"},
            "embedded_nul": {"token": NEW[:31] + "\0" + NEW[32:]},
            "extra": {"token": NEW, "other": "ignored"},
            "path_like_field": {"token": NEW, "unexpected/field": "ignored"},
            "absolute_looking_field": {"token": NEW, "/run/fixture-marker": "ignored"},
            "extra_without_token": {"other": NEW, "unexpected/field": "ignored"},
        }
        unusual = {
            "malformed": '{"request_id": "' + RAW_MARKER + '",',
            "two_documents": response({"token": NEW}) + response({"token": OLD}),
            "duplicate_key": '{"data":{"data":{"token":"' + NEW + '","token":"' + OLD + '"}}}',
            "invalid_structure": json.dumps({"data": [{"token": NEW}]}),
            "invalid_constant": '{"data":{"data":{"token":"' + NEW + '"}},"bad":NaN}',
        }
        print(unusual.get(case, response(fields.get(case, {"token": NEW}))))
        return 0
    if command == "sleep":
        assert args == ["5"]
        return 0
    failure = {
        "install": "directory_failure",
        "mktemp": "mktemp_failure",
        "chown": "ownership_failure",
        "chmod": "mode_failure",
        "mv": "rename_failure",
    }
    if failure[command] == case:
        return 1
    binary = shutil.which(command, path=os.environ["FIXTURE_TOOL_PATH"])
    os.execv(binary, [command, *args])


def fingerprint():
    meta = TOKEN.stat()
    return TOKEN.read_bytes(), meta.st_ino, stat.S_IMODE(meta.st_mode), meta.st_uid, meta.st_gid


def run_tests(system):
    unit = system / "etc/systemd/system/signal-provision-secrets.service"
    lines = unit.read_text().splitlines()
    launch = next(line.split("=", 1)[1] for line in lines if line.startswith("ExecStart="))
    tool_path = next(line.removeprefix('Environment="PATH=').removesuffix('"')
                     for line in lines if line.startswith('Environment="PATH='))
    script, = shlex.split(launch)
    bash = Path(script).read_text().splitlines()[0].removeprefix("#!")
    python = str(Path(sys.executable).resolve())
    mount = str(Path(shutil.which("mount")).resolve())
    for path in ("/run", "/tmp"):
        subprocess.run([mount, "-t", "tmpfs", "-o", "mode=0755", "tmpfs", path], check=True)
    subprocess.run([bash, "-n", script], check=True)

    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        shim = root / "shim"
        shim.mkdir()
        # Copy into the private /tmp, which may hide the original checkout.
        helpers = root / "fixture.py"
        helpers.write_text(FIXTURE_SOURCE)
        for command in ("vault", "sleep", "install", "mktemp", "chown", "chmod", "mv"):
            wrapper = shim / command
            wrapper.write_text(f'#!{bash}\nexec {shlex.quote(python)} {shlex.quote(str(helpers))} --fake {command} "$@"\n')
            wrapper.chmod(0o700)

        trace = root / "commands"
        env = {
            "PATH": f"{shim}:{tool_path}",
            "FIXTURE_TOOL_PATH": tool_path,
            "VAULT_ROLE_ID": ROLE_ID,
            "VAULT_SECRET_ID": SECRET_ID,
            "FIXTURE_TRACE": str(trace),
        }
        root_guard = root / "guard"
        root_guard.write_bytes(b"fixture guard")

        def seed():
            TOKEN.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
            TOKEN.write_bytes((OLD + "\n").encode())
            TOKEN.chmod(0o400)

        def run(case, existing, success=False):
            if TOKEN.exists():
                TOKEN.unlink()
            if TOKEN.parent.exists():
                TOKEN.parent.rmdir()
            if existing:
                seed()
            old = fingerprint() if existing else None
            trace.write_text("")
            command = [bash, "-x", script]
            if case == "write_failure":
                # Suppress SIGXFSZ and let printf get a failed write to its
                # actual temporary file. The fake Vault only writes to pipes.
                command = [bash, "-c", 'trap "" XFSZ; ulimit -f 0; exec "$@"', "--", *command]
            result = subprocess.run(
                command, env=dict(env, FIXTURE_CASE=case), capture_output=True, timeout=15
            )
            output = result.stdout + result.stderr
            for marker in (OLD, NEW, AUTH, ROLE_ID, SECRET_ID, RAW_MARKER):
                assert marker.encode() not in output, f"{case}: sensitive output"
            assert (result.returncode == 0) == success, (case, existing, output.decode(errors="replace"))
            if success:
                published = fingerprint()
                assert published[0] == (NEW + "\n").encode()
                assert published[2:] == (0o400, 0, 0)
                assert not old or old[1] != published[1]
                meta = TOKEN.parent.stat()
                assert (stat.S_IMODE(meta.st_mode), meta.st_uid, meta.st_gid) == (0o700, 0, 0)
            elif existing:
                assert fingerprint() == old, (case, "previous publication changed")
            else:
                assert not TOKEN.exists(), (case, "unexpected first publication")
            assert not list(TOKEN.parent.glob(".token.*")), (case, "temporary file leaked")
            assert root_guard.read_bytes() == b"fixture guard"
            assert not Path("/run/fixture-marker").exists()
            commands = trace.read_text().splitlines()
            if case != "write_failure":
                expected_logins = 6 if case in {"login_failure", "invalid_login_response"} else 2 if case == "retry_success" else 1
                assert commands.count("vault write") == expected_logins, (case, commands)
                expected_reads = 0 if expected_logins == 6 else 1
                assert commands.count("vault read") == expected_reads, (case, commands)
            if case in early_failures:
                assert not any(line.startswith(("install ", "mktemp ", "mv ")) for line in commands)
            print(f"PASS {case} ({'refresh' if existing else 'initial'})")

        early_failures = (
            "login_failure", "invalid_login_response", "read_failure", "malformed",
            "two_documents", "duplicate_key", "invalid_structure", "invalid_constant",
            "missing", "null", "non_string", "boolean", "empty", "short", "long",
            "non_hex", "uppercase", "embedded_space", "embedded_newline", "final_newline",
            "embedded_nul", "extra", "path_like_field", "absolute_looking_field", "extra_without_token",
        )
        publication_failures = (
            "directory_failure", "mktemp_failure", "write_failure", "ownership_failure",
            "mode_failure", "rename_failure",
        )
        run("valid", False, success=True)
        run("valid", True, success=True)
        run("retry_success", False, success=True)
        for case in (*early_failures, *publication_failures):
            run(case, False)
            run(case, True)


if __name__ == "__main__":
    if sys.argv[1] == "--fake":
        sys.exit(fake_command(sys.argv[2], sys.argv[3:]))
    if sys.argv[1] == "--isolated":
        FIXTURE_SOURCE = Path(__file__).read_text()
        run_tests(Path(sys.argv[2]))
    else:
        subprocess.run(
            ["unshare", "--user", "--map-root-user", "--mount", "--propagation", "private",
             sys.executable, __file__, "--isolated", sys.argv[1]],
            check=True,
        )
