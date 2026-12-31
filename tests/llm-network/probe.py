import json
import socket
import sys
import urllib.request

mode, *targets = sys.argv[1:]
if mode not in ("open", "isolated"):
    raise SystemExit("Expected open or isolated probe mode")

if mode == "isolated":
    request = urllib.request.Request(
        "http://b9r-proxy-llm:8317/v1/chat/completions",
        data=b'{"model":"fixture","messages":[{"role":"user","content":"ping"}]}',
        headers={"Authorization": "Bearer ci-inference-key", "Content-Type": "application/json"},
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(request, timeout=10) as response:
        if json.load(response)["choices"][0]["message"]["content"] != "B9R_POC_OK":
            raise SystemExit("Unexpected inference response")
    print("B9R_POC_OK")

for target in targets:
    host, port = target.rsplit(":", 1)
    try:
        with socket.create_connection((host, int(port)), timeout=4 if mode == "open" else 2):
            pass
    except OSError:
        if mode == "open":
            raise
    else:
        if mode == "isolated":
            raise SystemExit(f"Forbidden direct connection: {target}")
        print(f"Connection to {target} succeeded")
