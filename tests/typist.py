"""Runs a program in a terminal of its own, and types what the arguments say.

  typist.py COLUMNSxROWS STEP... -- PROGRAM ARGUMENT...

A step is `=TEXT`, which waits until the program shows that, or anything else, which is typed. Backslashes work as in
Python. It says which step failed, and ends like the program."""
import os, pty, re, select, struct, sys, time, fcntl, termios

size, *rest = sys.argv[1:]
end = rest.index('--')
steps, program = rest[:end], rest[end + 1:]
columns, rows = map(int, size.split('x'))
pid, fd = pty.fork()
if pid == 0:
    os.environ['TERM'] = 'xterm-256color'
    time.sleep(0.1)  # Until the terminal has its size.
    os.execvp(program[0], program)
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', rows, columns, 0, 0))
shown, everything, over = b'', b'', False


def read(seconds):
    """Reads what the program shows. The commands that move the cursor or change colours don't count."""
    global shown, everything, over
    if over or not select.select([fd], [], [], seconds)[0]:
        return
    try:
        part = os.read(fd, 65536)
    except OSError:  # It has ended.
        part = b''
    over = not part
    shown += part
    everything += part


def text():
    return re.sub(rb'\x1b(\[[0-9;?<>=]*[ -/]*[@-~]|[\]P][^\x07\x1b]*(\x07|\x1b\\)|[78=>])', b'', shown).decode(errors='replace')


for n, step in enumerate(steps):
    if not step.startswith('='):
        shown = b''
        os.write(fd, step.encode().decode('unicode_escape').encode('latin1'))
        continue
    limit = time.time() + 15
    while step[1:] not in text() and not over and time.time() < limit:
        read(0.1)
    if step[1:] not in text():
        print(f'step {n + 1} failed: {step[1:]} never came. It showed:\n{text()[-3000:]}')
        os.kill(pid, 15)
        sys.exit(1)
limit = time.time() + 5
while not over and time.time() < limit:
    read(0.1)
if not over:
    print("it didn't end")
    os.kill(pid, 15)
    sys.exit(1)
# The last thing it does is to leave the screen that it had for itself.
if everything.rfind(b'\x1b[?1049h') > everything.rfind(b'\x1b[?1049l'):
    print('the terminal is not as it was before')
    sys.exit(1)
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
