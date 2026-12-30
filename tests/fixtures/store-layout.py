#!/usr/bin/env python3
# Hand liberttyd a window layout as the app does (`storeLayout`): for
# tests/layout-test.sh, which has no app. Prints liberttyd's answer.
#   store-layout.py SOCKET CLIENT local|host FILE   (FILE: the layout's bytes; empty: none)
import json, socket, struct, sys
from contextlib import ExitStack
from uuid import uuid4

HELLO, STORE_LAYOUT, WELCOME, RESULT = 1, 17, 101, 105
WORKSPACE_VIEW, EVENT = 33, 108

def send(s, kind, payload):
    s.sendall(struct.pack("<IB", len(payload) + 1, kind) + payload)

def receive(s):
    head = b""
    while len(head) < 5:
        chunk = s.recv(5 - len(head))
        if not chunk:
            raise SystemExit("liberttyd closed the connection")
        head += chunk
    length, kind = struct.unpack("<IB", head)
    body = b""
    while len(body) < length - 1:
        chunk = s.recv(length - 1 - len(body))
        if not chunk:
            raise SystemExit("liberttyd closed the connection")
        body += chunk
    return kind, body

def request(path, kind, payload):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(5)
        s.connect(path)
        send(s, HELLO, json.dumps({"version": 1, "client": "layout-test"}).encode())
        assert receive(s)[0] == WELCOME
        send(s, kind, payload)
        reply, body = receive(s)
        assert reply == RESULT, reply
        return body


def store(path, client, local, layout, **fields):
    header = json.dumps(dict(client=client, local=local, **fields)).encode()
    return request(path, STORE_LAYOUT, struct.pack("<I", len(header)) + header + layout)


def check_edits(path, client, layout):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier

    def load():
        reply = request(path, 18, json.dumps({"client": client, "local": True}).encode())
        length, = struct.unpack("<I", reply[:4])
        return json.loads(reply[4:4 + length]), json.loads(reply[4 + length:])

    def edit(action, **fields):
        body = dict(client=client, local=True, action=action, **fields)
        return json.loads(request(path, 32, json.dumps(body).encode()))

    header, state = load()
    revision = header["revision"]
    pane = state["windows"][0]["tabs"][0]["panes"]["children"][0]["session"]
    barrier = Barrier(2)
    def rename(name):
        barrier.wait()
        return edit(dict(kind="tab", op="rename", id=pane, title=name), ifRevision=revision)
    with ThreadPoolExecutor(2) as pool:
        replies = list(pool.map(rename, ["first", "second"]))
    assert sum(r["ok"] for r in replies) == 1, replies
    assert any(r.get("result") == "conflict" for r in replies), replies
    current, saved = load()
    assert current["revision"] != revision
    assert saved["windows"][0]["tabs"][0]["title"] == ("first" if replies[0]["ok"] else "second")
    # A disconnected writer comes back with an old snapshot or deletion.
    for stale in [layout, b""]:
        assert json.loads(store(path, client, True, stale, ifRevision=revision))["result"] == "conflict"
    assert load() == (current, saved)
    # An explicit zoom can be repeated without advancing the revision.
    zoom = dict(kind="zoom", id=pane, mode="on")
    applied = edit(zoom, ifRevision=current["revision"])
    assert applied["ok"] and edit(zoom)["revision"] == applied["revision"]
    # Restore the fixture using the same unversioned request an old Mac sends.
    assert json.loads(store(path, client, True, layout))["ok"]


def check_workspace_views(path, layout, previous=None):
    panes = json.loads(layout)["windows"][0]["tabs"][0]["panes"]["children"]
    first = dict(session=panes[0]["session"], zoomed=False)
    second = dict(session=panes[1]["session"], zoomed=True)
    workspace = previous["workspace"] if previous else str(uuid4())

    def change(s, key, view, **fields):
        send(s, WORKSPACE_VIEW, json.dumps(dict(workspace=key, view=view, **fields)).encode())

    def update(s):
        kind, body = receive(s)
        assert kind == EVENT, (kind, body)
        return json.loads(body)

    with ExitStack() as sockets:
        def watch(key, seed):
            s = sockets.enter_context(socket.socket(socket.AF_UNIX))
            s.settimeout(5)
            s.connect(path)
            send(s, HELLO, json.dumps({"version": 1, "client": "workspace-view-test"}).encode())
            kind, body = receive(s)
            assert kind == WELCOME and "workspaceViews" in json.loads(body)["features"]
            change(s, key, seed)
            return s, update(s)

        a, initial = watch(workspace, first)
        if previous:
            assert initial == previous["update"], (initial, previous["update"])
            return
        b, joined = watch(workspace, second)
        assert joined == initial and joined["reply"] and joined["view"] == first, joined
        other_key = str(uuid4())
        other, private = watch(other_key, first)
        change(a, workspace, second, revision=initial["revision"])
        accepted, broadcast = update(a), update(b)
        assert accepted["view"] == second and accepted["revision"] != initial["revision"]
        assert accepted["reply"] and broadcast == dict(accepted, reply=False)
        change(b, workspace, first, revision=initial["revision"])
        assert update(b) == accepted  # A stale writer gets the canonical view.
        change(other, other_key, first, revision=private["revision"])
        assert update(other) == private  # No events from the other workspace.
        b.close()
        _, rejoined = watch(workspace, first)
        assert rejoined == accepted
        tree = dict(second, tabs=[dict(panes=dict(axis="h", ratio=0.5, children=[
            dict(session=first["session"]), dict(session=second["session"]) ]))])
        change(other, other_key, tree, revision=private["revision"])
        current = update(other)
        assert current["view"] == tree
        stale = dict(tree, tabs=[dict(tree["tabs"][0], title="stale")])
        change(other, other_key, stale, revision=private["revision"])
        assert update(other) == current
        # Even a Mac whose entire last tab has gone can join the live tree.
        old_layout = json.loads(layout)
        old_layout["windows"][0]["tabs"] = [dict(workspaceID=other_key, panes=dict(session="gone"))]
        old_bytes = json.dumps(old_layout).encode()
        assert json.loads(store(path, "late-join", False, old_bytes))["ok"]
        def load_host(trees):
            body = request(path, 18, json.dumps(dict(client="late-join", local=False, workspaceTrees=trees)).encode())
            return body[4 + struct.unpack("<I", body[:4])[0]:]
        joined = json.loads(load_host(True))["windows"][0]["tabs"][0]
        assert joined["panes"] == tree["tabs"][0]["panes"] and joined["zoomed"] == joined["focused"] == 1
        assert load_host(False) == old_bytes
        assert json.loads(store(path, "late-join", False, b""))["ok"]
        for malformed in [dict(tree, session="missing"), dict(tree, tabs=tree["tabs"] * 2),
                          dict(first, tabs=[dict(panes=dict(session=first["session"], directory="/tmp"))])]:
            answer = request(path, WORKSPACE_VIEW, json.dumps(dict(workspace=str(uuid4()), view=malformed)).encode())
            assert json.loads(answer)["error"] == "bad workspace structure"
        return dict(workspace=workspace, update=accepted)


if __name__ == "__main__":
    path, client, where, file = sys.argv[1:5]
    with open(file, "rb") as f:
        layout = f.read()
    if sys.argv[5:] == ["--check-edits"]:
        check_edits(path, client, layout)
    elif sys.argv[5:] == ["--check-views"]:
        print(json.dumps(check_workspace_views(path, layout)))
    elif len(sys.argv) == 7 and sys.argv[5] == "--check-recovered-view":
        with open(sys.argv[6]) as checkpoint:
            check_workspace_views(path, layout, previous=json.load(checkpoint))
    elif not sys.argv[5:]:
        print(store(path, client, where == "local", layout).decode())
    else:
        sys.exit("unknown layout check")
