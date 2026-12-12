"""Tiny fake of Thymer's MCP-over-HTTP endpoint, for tests. Usage: fake_mcp.py PORT"""
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

SESSION = "fake-session-1"
CALLS = []
GEN = [1]


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, status, body=None, sid=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        if sid:
            self.send_header("MCP-Session-Id", sid)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        global SESSION
        if self.path == "/expire":  # test hook: invalidate the current session
            GEN[0] += 1
            SESSION = "fake-session-%d" % GEN[0]
            return self._send(200, {})
        self._send(200, CALLS)  # test hook: dump the tool calls received

    def do_POST(self):
        msg = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        m = msg.get("method")
        if m == "initialize":
            return self._send(200, {"jsonrpc": "2.0", "id": msg["id"], "result": {"protocolVersion": "2025-03-26"}}, SESSION)
        if self.headers.get("MCP-Session-Id") != SESSION:
            return self._send(400, {"error": "bad session"})
        if m == "notifications/initialized":
            return self._send(202)
        p = msg["params"]
        CALLS.append({"tool": p["name"], "args": p["arguments"]})
        tool, a = p["name"], p["arguments"]
        if tool == "list_workspaces":
            out = {"active_workspace_guid": "WS1"}
        elif tool == "list_collections":
            out = {"collections": [{"guid": "CJ", "name": "Journal"}, {"guid": "C1", "name": "Notes"}, {"guid": "C2", "name": "Books"}]}
        elif tool == "search":
            out = {
                "matching_records": [{"guid": "R1", "name": "Linux", "collection_guid": "C1", "type": "document"}],
                "pages": [
                    {"record_guid": "R2", "record_name": "Intro Doc", "collection_guid": "C2", "items": [{"text": "the editor\n combines   power"}]},
                    {"record_guid": "R1", "record_name": "Linux", "collection_guid": "C1", "items": [{"text": "dup of title match"}]},
                ],
            }
        elif tool == "get_line_items":
            def it(guid, typ, text="", parent="REC", kids=(), meta=None, segs=None, done=False):
                return {"guid": guid, "type": typ, "text": text, "parent_guid": parent, "children": list(kids),
                        "meta_properties": meta or {}, "done": done,
                        "segments": segs if segs is not None else ([{"type": "text", "text": text}] if text else [])}
            out = {"record_name": "Linux", "items": [
                it("h", "heading", "Arch", kids=["l1", "t1"], meta={"hsize": 2}),
                it("l1", "ulist", "see ", parent="h", segs=[{"type": "text", "text": "see "}, {"type": "ref", "text": "R2"}]),
                it("t1", "task", "ship it", parent="h", done=True),
            ]}
        elif tool == "get_record_properties":
            titles = {"R1": "Linux", "R2": "Intro Doc"}
            out = {"properties": {"Title": {"value": ["text", titles.get(a["record"], "?")]}}}
        elif tool == "create_record":
            out = {"guid": "NEW1", "title": a["title"]}
        elif tool == "boom":
            return self._send(200, {"jsonrpc": "2.0", "id": msg["id"], "result": {"isError": True, "content": [{"type": "text", "text": "kaboom"}]}})
        else:
            out = {}
        self._send(200, {"jsonrpc": "2.0", "id": msg["id"], "result": {"content": [{"type": "text", "text": json.dumps(out)}]}})


HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
