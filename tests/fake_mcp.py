"""Tiny fake of Thymer's MCP-over-HTTP endpoint, for tests. Usage: fake_mcp.py PORT"""
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

SESSION = "fake-session-1"
CALLS = []
GEN = [1]
RECORD = "R1"
DB, ROOT, COUNTER = {}, [], [0]


def fresh():
    DB.clear()
    ROOT.clear()
    COUNTER[0] = 0

    def add(guid, typ, text, parent=None, meta=None, segs=None, done=False):
        DB[guid] = {"guid": guid, "type": typ, "text": text, "parent_guid": parent or RECORD, "children": [],
                    "meta_properties": meta or {}, "done": done,
                    "segments": segs if segs is not None else ([{"type": "text", "text": text}] if text else [])}
        (DB[parent]["children"] if parent else ROOT).append(guid)

    add("h", "heading", "Arch", meta={"hsize": 2})
    add("l1", "ulist", "see ", "h", segs=[{"type": "text", "text": "see "}, {"type": "ref", "text": "R2"}])
    add("t1", "task", "ship it", "h", done=True)
    DB["t1"]["taskstatus"] = "done"
    add("t2", "task", "started one", "h")
    DB["t2"]["taskstatus"] = "started"
    add("b", "ulist", "b", "h")
    add("b1", "ulist", "b1", "b")


def flat():
    out = []

    def walk(g):
        out.append(json.loads(json.dumps(DB[g])))
        for c in DB[g]["children"]:
            walk(c)

    for g in ROOT:
        walk(g)
    return out


fresh()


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
        if self.path == "/reset":
            fresh()
            CALLS.clear()
            return self._send(200, {})
        if self.path == "/touch":  # simulate an edit made in Thymer itself
            DB["t1"]["text"] += "!"
            return self._send(200, {})
        if self.path == "/state":
            return self._send(200, flat())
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
        elif tool == "search" and a.get("query") in ("Neovim", "Intro Doc"):
            q = a["query"]
            out = {"matching_records": [{"guid": "R3" if q == "Neovim" else "R2", "name": q, "collection_guid": "C1", "type": "document"}]}
        elif tool == "search":
            out = {
                "matching_records": [{"guid": "R1", "name": "Linux", "collection_guid": "C1", "type": "document"}],
                "pages": [
                    {"record_guid": "R2", "record_name": "Intro Doc", "collection_guid": "C2", "items": [{"text": "the editor\n combines   power"}]},
                    {"record_guid": "R1", "record_name": "Linux", "collection_guid": "C1", "items": [{"text": "dup of title match"}]},
                ],
            }
        elif tool == "get_line_items":
            out = {"record_name": "Linux", "items": flat()}
        elif tool == "update_line_item":
            it = DB[a["line_item"]]
            if "content" in a:
                it["text"] = a["content"]
                it["segments"] = [{"type": "text", "text": a["content"]}]
            if "type" in a:
                it["type"] = a["type"]
            if "heading_size" in a:
                it["meta_properties"]["hsize"] = a["heading_size"]
            out = {"guid": it["guid"], "updated": True}
        elif tool == "create_line_item":
            COUNTER[0] += 1
            guid = "N%d" % COUNTER[0]
            parent, after = a.get("parent"), a.get("after")
            if after and not parent:
                parent = DB[after]["parent_guid"] if DB[after]["parent_guid"] != RECORD else None
            sibs = DB[parent]["children"] if parent else ROOT
            idx = sibs.index(after) + 1 if after else 0
            sibs.insert(idx, guid)
            DB[guid] = {"guid": guid, "type": a["type"], "text": a.get("content", ""), "parent_guid": parent or RECORD,
                        "children": [], "meta_properties": {"hsize": a["heading_size"]} if "heading_size" in a else {},
                        "done": False, "segments": [{"type": "text", "text": a.get("content", "")}]}
            out = {"created": True, "guid": guid}
        elif tool == "set_task_status":
            it = DB[a["line_item"]]
            it["taskstatus"] = a["status"]
            it["done"] = a["status"] == "done"
            out = {"guid": it["guid"], "updated": True, "status": a["status"]}
        elif tool == "trash_line_item":
            it = DB[a["line_item"]]
            if not it["children"]:  # like Thymer: a parent with children is silently kept
                parent = it["parent_guid"]
                (DB[parent]["children"] if parent in DB else ROOT).remove(it["guid"])
                del DB[it["guid"]]
            out = {"deleted": True, "guid": it["guid"]}
        elif tool == "get_record_properties":
            titles = {"R1": "Linux", "R2": "Intro Doc", "R3": "Neovim"}
            out = {"properties": {"Title": {"value": ["text", titles.get(a["record"], "?")]}}}
        elif tool == "create_record":
            out = {"guid": "NEW1", "title": a["title"]}
        elif tool == "boom":
            return self._send(200, {"jsonrpc": "2.0", "id": msg["id"], "result": {"isError": True, "content": [{"type": "text", "text": "kaboom"}]}})
        else:
            out = {}
        self._send(200, {"jsonrpc": "2.0", "id": msg["id"], "result": {"content": [{"type": "text", "text": json.dumps(out)}]}})


HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
