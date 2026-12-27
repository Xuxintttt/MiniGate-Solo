#!/usr/bin/python3 -I
"""Local, one-shot password transport. No credential storage or command-line secret."""
import os,sys,resource,subprocess,select,time,getpass,stat
from pathlib import Path
HOME=Path('/Library/MiniGateSolo')
AUTH=b'[MGS-LOCAL-OS]'
CHECK=b'[MGS-LOCAL-CHECK]'
def require(flag,why):
    if not flag:raise ValueError(why)
def request(password):
    require(0<len(password)<=1024 and all(x not in password for x in [0,10,13]),'请输入本机登录密码')
    st=(HOME/'solo.py').lstat()
    require(st.st_uid==0 and stat.S_ISREG(st.st_mode) and not st.st_mode&0o022,'本机控制组件需要修复')
    # Never use a previous sudo authorisation. A second, mandatory directory
    # check in solo.py applies even if sudo did not need to prompt.
    p=subprocess.Popen(['/usr/bin/sudo','-k','-S','-p',AUTH.decode(),'--','/usr/bin/python3','-I',HOME/'solo.py','disconnect'],
        stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,bufsize=0,
        cwd='/',env=dict(PATH='/usr/bin:/usr/sbin:/bin:/sbin',LC_ALL='C'))
    try:
        buf=b'';first=False;end=time.monotonic()+25
        while time.monotonic()<end:
            ok,_,_=select.select([p.stdout],[],[],.5)
            if not ok:continue
            data=os.read(p.stdout.fileno(),1024)
            require(data,'未获授权，或登录密码不正确。网络模式未切换。')
            buf+=data
            if buf.endswith(AUTH):
                require(not first,'登录密码不正确，未切换网络。')
                p.stdin.write(password);p.stdin.write(b'\n');first=True
                buf=b''
            elif buf.endswith(CHECK):
                p.stdin.write(password)
                p.stdin.close()
                for i in range(len(password)):password[i]=0
                p.wait(timeout=170)
                output=p.stdout.read(4096).decode('utf-8','replace').strip()
                require(not p.returncode,output if output and len(output)<256 else '未通过本机检查，保持保护')
                print(output or '已恢复直连')
                return
            require(len(buf)<=2048,'无法完成本机授权')
        raise ValueError('授权超时，未切换网络')
    finally:
        if not p.stdin.closed:p.stdin.close()
        if p.poll() is None:
            try:p.wait(timeout=4)
            except subprocess.TimeoutExpired:pass
        p.stdout.close()
def main():
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    require(501<=os.getuid()==os.stat('/dev/console').st_uid,'请在配对的 Mac 登录账户操作')
    if not (HOME/'enabled').exists() and not (HOME/'stop').exists():
        print('单机网关已断开');return
    require(Path(__file__).resolve()==HOME/'release.py','请使用已安装的恢复入口')
    if sys.argv[1:]==['--panel'] and stat.S_ISFIFO(os.fstat(0).st_mode):
        secret=bytearray(sys.stdin.buffer.read(1025))
    elif len(sys.argv)==1 and sys.stdin.isatty():
        print('独立浏览器会重新核对，内嵌网页和未识别的浏览器请先自行检查。')
        p=subprocess.run(['/usr/bin/osascript','-l','JavaScript',HOME/'browser.js','review'],capture_output=True,timeout=28)
        require(p.returncode==0,'无法核对网页，未切回直连')
        import json
        report=json.loads(p.stdout)
        for row in report['rows']:
            print(row['name'],'·',('已核对，相关页面 '+str(row['matches'])+' 个') if row['state']=='checked' else '无法核对')
        require(not report['held'] and not report['unsupported'],'请保存并退出无法核对的浏览器，未恢复直连')
        print('恢复国内直连前将正常关闭 Claude 网页、桌面和 Code，必要时强制结束确认过的残留进程。请先保存工作。')
        if input('确认断开并恢复请输入 1，其他输入取消 > ').strip()!='1':print('已取消');return
        secret=bytearray(getpass.getpass('本机当前登录密码（不会显示）> '),'utf-8')
    else:raise ValueError('请使用面板或桌面恢复工具')
    try:request(secret)
    finally:
        for i in range(len(secret)):secret[i]=0
if __name__=='__main__':
    try:main()
    except ValueError as e:print(str(e)[:250],file=sys.stderr);sys.exit(1)
    except (Exception,KeyboardInterrupt):
        print('未能完成授权或检查，请在面板核对当前状态。',file=sys.stderr);sys.exit(1)
