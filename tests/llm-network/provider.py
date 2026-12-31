import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class Provider(BaseHTTPRequestHandler):
    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if (self.path != "/v1/chat/completions"
                or self.headers.get("Authorization") != "Bearer ci-provider-key"
                or data.get("model") != "fixture"):
            self.send_error(400)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps({
            "id": "chatcmpl-fixture", "object": "chat.completion", "created": 1,
            "model": "fixture",
            "choices": [{"index": 0, "finish_reason": "stop",
                         "message": {"role": "assistant", "content": "B9R_POC_OK"}}],
        }).encode())


HTTPServer(("0.0.0.0", 18080), Provider).serve_forever()
