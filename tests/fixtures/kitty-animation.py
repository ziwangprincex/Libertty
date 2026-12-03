#!/usr/bin/env python3
"""Show a two-frame kitty animation: the root image is red, one more frame is
blue, both 150 ms, played in a loop, placed over four cells. The terminal
advances it once a frame is prepared; without that every animation stayed on
its first frame."""
import base64, sys, time

red = base64.b64encode(bytes([255, 0, 0, 255]) * 4).decode()
blue = base64.b64encode(bytes([0, 0, 255, 255]) * 4).decode()
out = sys.stdout.buffer
ESC = b"\x1b_"
ST = b"\x1b\\"


def cmd(control, payload=b""):
    out.write(ESC + b"G" + control + b";" + payload + ST)


cmd(b"a=T,f=32,s=2,v=2,i=1,q=1", red.encode())
# The root frame's own gap: without one it is never shown.
cmd(b"a=a,r=1,z=150,i=1")
cmd(b"a=f,f=32,s=2,v=2,i=1,z=150,q=1", blue.encode())
cmd(b"a=p,i=1,c=2,r=2")
cmd(b"a=a,i=1,s=3")
out.write(b"\r\nkitty animation: image 1, 2 frames, 150 ms each, playing\r\n")
out.flush()
time.sleep(60)
