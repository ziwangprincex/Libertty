#!/usr/bin/env python3
# Hand liberttyd a window layout as the app does (`storeLayout`): for
# tests/layout-test.sh, which has no app. Prints liberttyd's answer.
#   store-layout.py SOCKET CLIENT local|host FILE   (FILE: the layout's bytes; empty: none)
import json, socket, struct, sys

HELLO, STORE_LAYOUT, WELCOME, RESULT = 1, 17, 101, 105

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

path, client, where, file = sys.argv[1:5]
with open(file, "rb") as f:
    layout = f.read()
s = socket.socket(socket.AF_UNIX)
s.settimeout(5)
s.connect(path)
send(s, HELLO, json.dumps({"version": 1, "client": "store-layout.py"}).encode())
kind, _ = receive(s)
assert kind == WELCOME, kind
header = json.dumps({"client": client, "local": where == "local"}).encode()
send(s, STORE_LAYOUT, struct.pack("<I", len(header)) + header + layout)
kind, body = receive(s)
assert kind == RESULT, kind
print(body.decode())
