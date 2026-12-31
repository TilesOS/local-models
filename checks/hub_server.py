"""A small stand-in for Hugging Face that misbehaves on request."""
import hashlib, http.server, json, os, socket, sys, threading, time

FILES = {"config.json": b'{"model_type":"llama"}', "model.safetensors": os.urandom(1 << 20) * 24}
seen = {"requests": [], "drops": 0}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a): pass

    def reply(self, code, body=b"", headers={}):
        self.send_response(code)
        for k, v in {"Content-Length": str(len(body)), **headers}.items(): self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/files":
            return self.reply(200, json.dumps([{"path": k, "size": len(v), "sha256": hashlib.sha256(v).hexdigest()} for k, v in FILES.items()]).encode())
        if self.path == "/seen":
            body = json.dumps(seen).encode(); seen["requests"].clear(); return self.reply(200, body)
        _, owner, mode, _, _, name = self.path.split("/", 5)
        body, span = FILES[name], self.headers.get("Range")
        seen["requests"].append([name, span])
        if mode == "gated": return self.reply(401)
        if mode == "gone": return self.reply(404)
        if mode == "code" and name == "config.json": body = b'{"auto_map":{"a":1}}  '
        if mode == "redirect" and "cdn" not in self.headers.get("Cookie", "") and owner != "cdn":
            return self.reply(302, headers={"Location": f"/cdn/{mode}/resolve/r/{name}"})
        if mode == "damaged": body = b"x" + body[1:]
        start = 0 if mode == "norange" or not span else int(span[6:].split("-")[0])
        self.send_response(206 if start or (span and mode != "norange") else 200)
        self.send_header("Content-Length", str(len(body) - start))
        if start or (span and mode != "norange"): self.send_header("Content-Range", f"bytes {start}-{len(body)-1}/{len(body)}")
        self.end_headers()
        step = 1 << 18
        for at in range(start, len(body), step):
            if mode == "drops" and name.startswith("model") and at - start >= 5 << 20:
                seen["drops"] += 1; self.close_connection = True; self.connection.shutdown(socket.SHUT_RDWR); return
            try: self.wfile.write(body[at:at + step])
            except OSError: return
            if mode in ("slow", "norange", "redirect") and name.startswith("model"): time.sleep(0.01)


http.server.ThreadingHTTPServer.handle_error = lambda *a: None  # Hanging up is the point.
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
threading.Thread(target=lambda: (sys.stdin.read(), os._exit(0)), daemon=True).start()
server.serve_forever()
