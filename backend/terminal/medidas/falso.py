"""Un modelo de mentira para comprobar qué manda OMP sin gastar GPU: contesta siempre lo mismo. python3 -I falso.py PUERTO"""

import http.server
import json
import sys


class Falso(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        base = {"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "falso"}
        for delta, fin in (({"role": "assistant", "content": "El faro mide 55 metros."}, None), ({}, "stop")):
            self.wfile.write(b"data: " + json.dumps({**base, "choices": [{"index": 0, "delta": delta, "finish_reason": fin}]}).encode() + b"\n\n")
        self.wfile.write(b"data: [DONE]\n\n")


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Falso).serve_forever()
