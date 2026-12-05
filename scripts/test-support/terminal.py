# -*- coding: utf-8 -*-
"""Run isolated commands with a controlling terminal (including curl | sh)."""
import errno, fcntl, json, os, pty, select, signal, struct, sys, termios, time

options = json.loads(sys.argv[1])
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', options.get('rows', 40), options.get('columns', 100), 0, 0))
pid = os.fork()
if pid == 0:
    os.close(master)
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
    for fd in (0, 1, 2):
        os.dup2(slave, fd)
    if slave > 2:
        os.close(slave)
    os.execvpe(options['command'][0], options['command'], os.environ)
os.close(slave)
output = b''
step = 0
deadline = time.monotonic() + options.get('timeout', 15)
transcript = open(options['transcript'], 'wb', buffering=0) if options.get('transcript') else None
try:
    while time.monotonic() < deadline:
        if select.select([master], [], [], .1)[0]:
            try:
                chunk = os.read(master, 65536)
            except OSError as error:
                if error.errno == errno.EIO:
                    break
                raise
            if not chunk:
                break
            output += chunk
            if transcript:
                transcript.write(chunk)
            steps = options.get('steps', [])
            if step < len(steps) and steps[step][0].encode() in output:
                os.write(master, steps[step][1].encode())
                step += 1
    else:
        raise AssertionError('Terminal timeout at step ' + str(step))
    _, status = os.waitpid(pid, 0)
    pid = None
    print(json.dumps({'code': os.waitstatus_to_exitcode(status), 'output': output.decode(errors='replace'), 'steps': step}))
finally:
    if transcript:
        transcript.close()
    if pid is not None:
        os.killpg(pid, signal.SIGTERM)
        os.waitpid(pid, 0)
    os.close(master)
