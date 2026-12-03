# Asks the terminal for its size — XTWINOPS CSI 14 t (text area in pixels),
# 16 t (a cell in pixels), 18 t and 19 t (text area in characters) — then
# turns on in-band size reports (mode 2048), and prints each reply with the
# escape byte taken off ("SIZE14 4;360;800t"), plus whether the replies agree
# with each other and with the pty. It then waits for the resize a probe step
# causes and prints the report that brings the new geometry.
import os, select, sys, termios, time, tty

fd = sys.stdin.fileno()
out = sys.stdout
# What came in but isn't answered yet: one read may carry several replies.
pending = b""


def read_report(deadline):
    """The next CSI ... t sequence, its bytes after ESC [ and through the t."""
    global pending
    while time.time() < deadline:
        while b"\x1b[" in pending:
            start = pending.index(b"\x1b[")
            end = pending.find(b"t", start)
            if end < 0:
                pending = pending[start:]
                break
            report = pending[start + 2:end]
            pending = pending[end + 1:]
            return report.decode("latin-1")
        if select.select([fd], [], [], 0.05)[0]:
            pending += os.read(fd, 256)
    return None


def numbers(report):
    return [int(v) for v in report.split(";") if v.isdigit()]


old = termios.tcgetattr(fd)
tty.setraw(fd)
try:
    os.write(1, b"\x1b[14t\x1b[16t\x1b[18t\x1b[19t")
    deadline = time.time() + 4
    replies = {}
    duplicates = 0
    while len(replies) < 4 and time.time() < deadline:
        r = read_report(deadline)
        if r is None:
            break
        if r.split(";")[0] in replies:
            duplicates += 1
        replies.setdefault(r.split(";")[0], r)
    # Print each in its own shape; a missing one leaves its line out.
    for key, label in [("4", "SIZE14"), ("6", "SIZE16"), ("8", "SIZE18"), ("9", "SIZE19")]:
        if key in replies:
            out.write("%s %st\n" % (label, replies[key]))
    if len(replies) == 4:
        cols, lines = os.get_terminal_size()
        pixels = numbers(replies["4"])       # 4;height;width
        cell = numbers(replies["6"])         # 6;height;width
        chars = numbers(replies["8"])        # 8;rows;cols
        screen = numbers(replies["9"])       # 9;rows;cols
        ok = (len(pixels) == 3 and len(cell) == 3 and len(chars) == 3 and len(screen) == 3
              and chars[1] == lines and chars[2] == cols and screen[1:] == chars[1:]
              and pixels[1] == chars[1] * cell[1] and pixels[2] == chars[2] * cell[2]
              and cell[1] > 0 and cell[2] > 0)
        out.write("SIZE-AGREE %s\n" % ("yes" if ok else "no: pty %dx%d" % (cols, lines)))
    # One terminal answers, also with the session held by liberttyd and its
    # copy beside this pane's: a second reply has no one to answer it.
    drain = time.time() + 0.3
    while True:
        r = read_report(drain)
        if r is None:
            break
        duplicates += 1
    out.write("SIZE-UNIQUE %s\n" % ("yes" if duplicates == 0 else "no: %d twice" % duplicates))
    # Mode 2048: enabling it reports the geometry at once.
    os.write(1, b"\x1b[?2048h")
    first = read_report(time.time() + 4)
    if first is not None:
        out.write("SIZE2048 %st\n" % first)
    out.write("SIZE-READY\n")
    out.flush()
    # A probe step resizes the window now: the report says the new grid.
    while True:
        r = read_report(time.time() + 8)
        if r is None:
            break
        if r.split(";")[0] == "48":
            if first is not None and numbers(r)[2] != numbers(first)[2]:
                out.write("SIZE-RESIZED changed %st\n" % r)
            else:
                out.write("SIZE-RESIZED same %st\n" % r)
            out.flush()
            # The resize reached one terminal only: a session liberttyd holds
            # has its copy beside this pane's, and it must not answer too.
            if read_report(time.time() + 0.3) is not None:
                out.write("SIZE-RESIZED twice\n")
            out.flush()
            break
    out.write("SIZE-DONE\n")
    out.flush()
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)
