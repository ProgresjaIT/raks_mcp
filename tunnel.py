"""Run the token-protected MCP endpoint and its reverse SSH tunnel."""

import argparse
import asyncio
from contextlib import suppress
from hmac import compare_digest
import os
import re
import socket
import sys

from starlette.responses import Response
import uvicorn

from server import create_server


def http_app(token: str, remote_bind: str):
    if not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", token):
        raise ValueError("Token RAKS MCP musi miec 32–128 znakow: litery, cyfry, _ lub -.")
    authorized = ("Bearer " + token).encode("ascii")
    hosts = {"localhost", "127.0.0.1", remote_bind}
    app = create_server([pattern for host in hosts for pattern in (host, host + ":*")]).streamable_http_app()

    async def protected(scope, receive, send):
        if scope["type"] != "http":
            await app(scope, receive, send)
            return
        headers = scope["headers"]
        auth = [value for name, value in headers if name == b"authorization"]
        if any(name == b"origin" for name, _ in headers):
            response = Response(status_code=403)
        elif scope["path"] != "/mcp":
            response = Response(status_code=404)
        elif len(auth) != 1 or not compare_digest(auth[0], authorized):
            response = Response(status_code=401, headers={"WWW-Authenticate": 'Bearer realm="raks-mcp"'})
        elif scope["method"] != "POST":
            response = Response(status_code=405, headers={"Allow": "POST"})
        else:
            await app(scope, receive, send)
            return
        await response(scope, receive, send)

    return protected


def ssh_args(options, local_port: int) -> list[str]:
    args = [
        options.ssh, "-N", "-T", "-p", options.ssh_port, "-l", options.ssh_user,
        "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
        "-o", "ExitOnForwardFailure=yes", "-o", "ConnectTimeout=15",
        "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3",
        "-R", f"{options.remote_bind}:{options.remote_port}:127.0.0.1:{local_port}",
    ]
    if options.identity_file:
        args += ["-i", options.identity_file, "-o", "IdentitiesOnly=yes"]
    return args + [options.ssh_host]


async def serve_tunnel(options) -> int:
    token = os.environ.pop("RAKS_MCP_TOKEN", "")
    app = http_app(token, options.remote_bind)
    http = uvicorn.Server(uvicorn.Config(
        app, host="127.0.0.1", lifespan="on", access_log=False,
        proxy_headers=False, timeout_graceful_shutdown=5,
    ))
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        http_task = asyncio.create_task(http.serve(sockets=[listener]))
        ssh = None
        ssh_task = None
        try:
            while not http.started:
                if http_task.done():
                    await http_task
                    raise RuntimeError("Nie udalo sie uruchomic lokalnego MCP.")
                await asyncio.sleep(0.05)
            local_port = listener.getsockname()[1]
            print(f"MCP URL po zestawieniu tunelu: http://{options.remote_bind}:{options.remote_port}/mcp", file=sys.stderr)
            print("Pozostaw to okno otwarte. Ctrl+C zamyka tunel i MCP.", file=sys.stderr)
            ssh = await asyncio.create_subprocess_exec(*ssh_args(options, local_port))
            ssh_task = asyncio.create_task(ssh.wait())
            await asyncio.wait((http_task, ssh_task), return_when=asyncio.FIRST_COMPLETED)
            if ssh_task.done():
                code = ssh_task.result()
                print(f"Polaczenie SSH zakonczone: {code}.", file=sys.stderr)
                return code if code >= 0 else 1
            await http_task
            return 0
        finally:
            if ssh is not None and ssh.returncode is None:
                with suppress(ProcessLookupError):
                    ssh.terminate()
            if ssh_task is not None:
                await ssh_task
            http.should_exit = True
            if not http_task.done():
                await http_task


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("ssh", "ssh_host", "ssh_user", "ssh_port", "remote_bind", "remote_port"):
        parser.add_argument(name)
    parser.add_argument("identity_file", nargs="?")
    try:
        if sys.platform != "win32":
            raise ValueError("RAKS MCP wymaga systemu Windows.")
        sys.exit(asyncio.run(serve_tunnel(parser.parse_args())))
    except KeyboardInterrupt:
        sys.exit(0)
    except (OSError, ValueError, RuntimeError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
