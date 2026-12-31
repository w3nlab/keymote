"""Run the actual Nginx locations on temporary loopback ports with verified TLS."""

import json
import os
import shutil
import socket
import ssl
import subprocess
from pathlib import Path
from time import monotonic, sleep

import httpx


def verify_proxy(root, port, headers):
    candidates = sorted(Path("../../.build").glob("nginx-*/objs/nginx"))
    nginx = os.getenv("NGINX_BIN") or shutil.which("nginx")
    if not nginx and candidates:
        nginx = str(candidates[-1].resolve())
    if not nginx:
        raise RuntimeError("Set NGINX_BIN to a TLS-enabled nginx executable")
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        proxy_port = probe.getsockname()[1]
    (root / "logs").mkdir()
    cert, key = root / "tls.crt", root / "tls.key"
    subprocess.run(
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "1",
            "-subj",
            "/CN=127.0.0.1",
            "-addext",
            "subjectAltName=IP:127.0.0.1",
            "-out",
            str(cert),
            "-keyout",
            str(key),
        ],
        stderr=subprocess.DEVNULL,
        check=True,
        timeout=15,
    )
    api = Path("deploy/nginx-location.conf").read_text().replace(":8765", ":" + port)
    hook = Path("deploy/telegram-location.conf").read_text()
    config = root / "nginx.conf"
    config.write_text(f"""
daemon off;
master_process off;
error_log logs/error.log;
pid nginx.pid;
events {{ worker_connections 64; }}
http {{
    access_log off;
    server {{
        listen 127.0.0.1:{proxy_port} ssl;
        ssl_certificate "{cert}";
        ssl_certificate_key "{key}";
        {api}
        {hook}
    }}
}}
""")
    args = [nginx, "-p", str(root), "-c", str(config)]
    subprocess.run([*args, "-t"], check=True, timeout=10)
    proxy = subprocess.Popen(args)
    try:
        with httpx.Client(
            base_url=f"https://127.0.0.1:{proxy_port}",
            headers=headers,
            verify=ssl.create_default_context(cafile=str(cert)),
            trust_env=False,
            timeout=5,
        ) as client:
            for _ in range(60):
                if proxy.poll() is not None:
                    raise RuntimeError("Nginx stopped before readiness")
                try:
                    project = client.get("/v1/info").raise_for_status().json()["project"]
                    break
                except httpx.ConnectError:
                    sleep(0.05)
            else:
                raise TimeoutError("Nginx failed to start")
            assert client.get("/telegram").status_code == 403
            assert client.get("/ag-ui").status_code == 404
            assert (
                client.get("/v2/bootstrap", headers={"Authorization": "Bearer invalid"}).status_code
                == 401
            )
            initial = client.get("/v2/bootstrap").raise_for_status().json()
            created = (
                client.post("/v2/projects", json={"name": "TLS 项目"}).raise_for_status().json()
            )
            changed = client.get(
                "/v2/events", params={"after": initial["cursor"], "once": "true"}
            ).raise_for_status()
            notices = [
                json.loads(line[5:])
                for line in changed.text.splitlines()
                if line.startswith("data:")
            ]
            assert len(notices) == 1 and notices[0]["projectId"] == created["id"]
            assert notices[0]["event"]["name"] == "registry.changed"
            print("V2 bootstrap, project creation and SSE through local TLS verified.")
            item = (
                client.post(
                    "/v1/tasks",
                    headers={"Idempotency-Key": "proxy"},
                    json={"project": project, "prompt": "检查代理"},
                )
                .raise_for_status()
                .json()
            )
            path = f"/v1/tasks/{item['id']}"
            received = []
            with client.stream("GET", path + "/events") as stream:
                stream.raise_for_status()
                for line in stream.iter_lines():
                    if not line.startswith("data:"):
                        continue
                    event = json.loads(line[5:])
                    if event["event"]["type"] == "TEXT_MESSAGE_CONTENT":
                        received.append(monotonic())
                        if len(received) == 1:
                            assert client.get(path).json()["status"] == "planning"
            assert client.get(path).json()["status"] == "succeeded"
            span = received[-1] - received[0]
            assert len(received) == 5 and span > 0.20
            print(f"Nginx HTTPS: {len(received)} incremental events spanning {span:.2f}s")
    finally:
        proxy.terminate()
        try:
            proxy.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proxy.kill()
            proxy.wait()
