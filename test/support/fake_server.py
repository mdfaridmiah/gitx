#!/usr/bin/env python3
"""Fake Git hosting server for gitx tests (test-only, never used at runtime).

Serves, on 127.0.0.1 over plain HTTP:
  GET  /api/v4/user                         GitLab: current user
  GET  /api/v4/personal_access_tokens/self  GitLab: token scopes/expiry
  GET  /2.0/user                            Bitbucket Cloud: current user
  *    /git/<repo>.git/...                   Git smart HTTP (git http-backend),
                                            Basic auth: any username, password = token

State comes from a JSON file (argv[1]):
  {"tokens": {"<token>": {"login": "...", "id": 1, "scopes": [...],
                           "expires_at": "2027-01-01"}},
   "repos":  {"<repo>": ["<login allowed to access>", ...]},
   "git_root": "/path/to/bare/repos"}

The chosen port is written to argv[2] (FAKE_SERVER_PORT pins it). Every authenticated request is appended
to argv[3] as "<method> <path> <login>" so tests can assert which account was
used. Tokens are re-read on every request, so tests can revoke them live.
"""
import base64
import http.server
import json
import os
import subprocess
import sys

STATE_FILE, PORT_FILE, LOG_FILE = sys.argv[1], sys.argv[2], sys.argv[3]


def state():
    with open(STATE_FILE) as f:
        return json.load(f)


def log(line):
    with open(LOG_FILE, "a") as f:
        f.write(line + "\n")


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, *args):  # keep test output clean
        pass

    def token(self):
        auth = self.headers.get("Authorization", "")
        if auth.startswith("Bearer "):
            return auth[len("Bearer "):]
        if auth.startswith("Basic "):
            try:
                user_pass = base64.b64decode(auth[len("Basic "):]).decode()
            except Exception:
                return None
            return user_pass.split(":", 1)[1] if ":" in user_pass else None
        return self.headers.get("PRIVATE-TOKEN")

    def user(self):
        tok = self.token()
        if tok is None:
            return None
        return state()["tokens"].get(tok)

    def send_json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def unauthorized(self, realm=True):
        self.send_response(401)
        if realm:
            self.send_header("WWW-Authenticate", 'Basic realm="fake"')
        self.send_header("Content-Type", "application/json")
        body = b'{"message":"401 Unauthorized"}'
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.route()

    def do_POST(self):
        self.route()

    def route(self):
        path = self.path.split("?", 1)[0]
        if path.startswith("/git/"):
            return self.git()
        user = self.user()
        if user is None:
            return self.unauthorized(realm=False)
        log(f"{self.command} {path} {user['login']}")
        if path == "/api/v4/user":
            return self.send_json(200, {"username": user["login"], "id": user["id"],
                                        "name": user.get("name", user["login"])})
        if path == "/api/v4/personal_access_tokens/self":
            scopes = user.get("scopes", [])
            if isinstance(scopes, str):  # "a,b" or "-" from the test registry
                scopes = [x for x in scopes.split(",") if x and x != "-"]
            expires = user.get("expires_at")
            return self.send_json(200, {"scopes": scopes,
                                        "expires_at": None if expires in (None, "-") else expires})
        if path == "/2.0/user":
            return self.send_json(200, {"username": user["login"],
                                        "uuid": "{%s}" % user["id"],
                                        "display_name": user.get("name", user["login"])})
        self.send_json(404, {"message": "404 Not Found"})

    def git(self):
        st = state()
        user = self.user()
        rest = self.path[len("/git/"):]
        repo = rest.split(".git", 1)[0]
        if user is None or user["login"] not in st["repos"].get(repo, []):
            log(f"{self.command} /git/{repo} DENIED")
            return self.unauthorized()
        log(f"{self.command} /git/{repo} {user['login']}")
        path, _, query = rest.partition("?")
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        env = {
            "PATH": os.environ.get("PATH", ""),
            "GIT_PROJECT_ROOT": st["git_root"],
            "GIT_HTTP_EXPORT_ALL": "1",
            "PATH_INFO": "/" + path,
            "QUERY_STRING": query,
            "REQUEST_METHOD": self.command,
            "CONTENT_TYPE": self.headers.get("Content-Type", ""),
            "CONTENT_LENGTH": str(len(body)),
            "HTTP_CONTENT_ENCODING": self.headers.get("Content-Encoding", ""),
            "GIT_PROTOCOL": self.headers.get("Git-Protocol", ""),
            "REMOTE_USER": user["login"],
            "REMOTE_ADDR": "127.0.0.1",
        }
        out = subprocess.run(["git", "http-backend"], input=body, env=env,
                             capture_output=True).stdout
        head, _, payload = out.partition(b"\r\n\r\n")
        if not payload and b"\n\n" in out:
            head, _, payload = out.partition(b"\n\n")
        status = 200
        headers = []
        for line in head.decode().splitlines():
            key, _, value = line.partition(":")
            if key.lower() == "status":
                status = int(value.strip().split()[0])
            elif key:
                headers.append((key, value.strip()))
        self.send_response(status)
        for key, value in headers:
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def main():
    # FAKE_SERVER_PORT pins the port (the Home Manager test needs it at eval
    # time); by default the OS picks a free one.
    port = int(os.environ.get("FAKE_SERVER_PORT", "0"))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
    with open(PORT_FILE + ".tmp", "w") as f:
        f.write(str(server.server_address[1]))
    os.rename(PORT_FILE + ".tmp", PORT_FILE)
    server.serve_forever()


if __name__ == "__main__":
    main()
