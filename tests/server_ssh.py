"""Run tests/server_linux.py's isolated network lab with an in-memory SSH peer.
Requires the Linux Go test executable (go test -c). No upstream interface,
no changes to system SSH, no production addresses contacted, no cloud login.
"""
import ctypes
import os
from pathlib import Path
import runpy
import shutil
import socket
import subprocess as sp
import sys
import threading
import time
import traceback

support = runpy.run_path(str(Path(__file__).with_name('server_linux.py')))
cmd, isolate = support['cmd'], support['isolate']
HOST, EXIT, PEER = support['HOST'], support['EXIT'], support['PEER']


def args(lab, role):
    return (str(lab.root / 'fixture'), '-test.run=^(TestSSHNamespace|TestSingleUseServerApproval)$',
            '-test.timeout=115s', '-test.v'), {
        'PATH': '/usr/sbin:/usr/bin:/sbin:/bin', 'HOME': str(lab.root),
        'MG_LAB_ROLE': role, 'MG_LAB_ROOT': str(lab.root),
        'MG_LAB_NAMESPACE': os.readlink('/proc/self/ns/net')}


def receiver(listener):
    while True:
        conn, addr = listener.accept()
        with conn:
            conn.sendall(addr[0].encode())


def until(path):
    for _ in range(180):
        if path.exists():
            return
        time.sleep(.05)
    raise RuntimeError('lab start timeout: ' + path.name)


def client(lab):
    isolate()
    (lab.root/'ready').touch()
    until(lab.root/'veth')
    cmd('ip', 'link', 'set', 'mac-lab', 'up')
    cmd('ip', 'addr', 'add', '9.9.9.1/24', 'dev', 'mac-lab')
    cmd('ip', 'addr', 'add', PEER + '/32', 'dev', 'mac-lab')
    cmd('ip', 'addr', 'add', '1.1.1.1/32', 'dev', 'lo')
    cmd('ip', 'route', 'add', EXIT + '/32', 'via', HOST)
    cmd('ip', 'route', 'add', HOST + '/32', 'dev', 'mac-lab', 'src', PEER)
    assert not cmd('ip', 'route', 'list', 'default')
    listener=socket.socket()
    listener.bind(('1.1.1.1',443))
    listener.listen()
    threading.Thread(target=receiver,args=(listener,),daemon=True).start()
    until(lab.root/'pin')
    flags,env=args(lab,'client')
    sp.run(flags,env=env,timeout=91,check=True)
    (lab.root/'passed').touch()
    until(lab.root/'done')


def main(binary):
    isolate()
    lab = support['Isolated'](180)
    shutil.copyfile(binary,lab.root/'fixture')
    (lab.root/'fixture').chmod(0o700)
    peer = os.fork()
    if not peer:
        try:
            client(lab)
        except BaseException:
            traceback.print_exc()
            os._exit(1)
        os._exit(0)
    server=None
    ended=False
    try:
        until(lab.root/'ready')
        support['network'](peer)
        (lab.root/'veth').touch()
        flags,env=args(lab,'server')
        server=sp.Popen(flags,env=env)
        for _ in range(2000):
            pid,code=os.waitpid(peer,os.WNOHANG)
            if pid:
                ended=True
                raise RuntimeError('client failed: '+str(code))
            if server.poll() is not None:
                raise RuntimeError('fixture terminated')
            if (lab.root/'passed').exists():
                break
            time.sleep(.05)
        assert (lab.root/'passed').exists()
        with socket.create_connection(('1.1.1.1',443),timeout=3) as ok:
            assert ok.recv(24).decode()==EXIT
        rejected=socket.socket()
        rejected.settimeout(2)
        rejected.bind((HOST,0))
        try:
            assert rejected.connect_ex(('1.1.1.1',443))!=0
        finally:
            rejected.close()
        print('PASS explicitly choosing the management address for a new outbound stream is blocked',flush=True)
        assert lab.invoke('restore')['status']=='restored'
        with socket.create_connection(('1.1.1.1',443),timeout=3) as ok:
            assert ok.recv(24).decode()==HOST
        (lab.root/'done').touch()
        _,code=os.waitpid(peer,0)
        ended=True
        assert code==0
        print('PASS removed lab policy, original source address observed on packets',flush=True)
    finally:
        if not ended:
            try:os.kill(peer,15)
            except ProcessLookupError:pass
            os.waitpid(peer,0)
        if server:
            server.terminate()
            server.wait(timeout=5)
        import json
        for p in lab.root.glob('private*/before.json'):
            d=json.loads(p.read_bytes())
            lab.timers.append(lab.session+'-'+d['tx'])
        lab.cleanup()


if __name__=='__main__':
    if len(sys.argv)!=3 or sys.argv[1]!='--isolated' or os.getuid()!=0:
        raise SystemExit('Use --isolated <linux go test binary> on a systemd test Linux OS')
    main(Path(sys.argv[2]).resolve(strict=True))
