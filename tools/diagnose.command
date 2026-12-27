#!/bin/zsh
# Public status only. Never request browser automation, root or keychain access.
set -eu
/usr/bin/python3 -I - <<'PY'
from pathlib import Path
import subprocess as sp,time,json,os,stat,re
p=Path('/Library/MiniGateSolo')
app=Path('/Applications/MiniGate Solo.app')
def cmd(*args):
    try:
        x=sp.run(args,capture_output=True,text=True,timeout=5)
        return x.stdout.strip() if x.returncode==0 else ''
    except Exception:return ''
def signed(path):
    return sp.run(['/usr/bin/codesign','--verify','--strict','--deep',path],stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode==0
def status(path):
    try:
        s=path.lstat()
        if s.st_uid!=0 or s.st_mode & 0o022 or not stat.S_ISREG(s.st_mode):return {}
        data=json.loads(path.read_bytes())
        return data if abs(time.time()-int(data['time']))<7 else {}
    except Exception:return {}
v=status(Path('/private/var/run/minigate-solo.status'))
on=(p/'enabled').exists()
where=cmd('/usr/sbin/networksetup','-getcurrentlocation')
ordinary=not on and where=='Automatic' and not (p/'stop').exists()
keys=set('egress_policy proxy_transport dns_transport guest_settings browser_settings filesystem_boundary management_boundary fail_closed udp_policy ipv6_policy exit_consistency'.split())
passed=set(v.get('checks',{}))
ok=on and not (p/'stop').exists() and where=='MiniGateSolo' and v.get('open') and v.get('until',0)>time.time() and passed==keys
print('\n  MiniGate Solo 4.7.0    本机只读诊断\n')
print('  当前模式    ', '国内直连' if ordinary else v.get('description') or '已核验出口' if ok else '未确认放行，请看面板')
print('  网络位置    ',where if where in ('Automatic','MiniGate','MiniGateSolo') else '其他')
print('  面板签名    ','通过' if signed(app) else '需要检查')
print('  转发许可    ',str(len(keys&passed))+' / 11' if on else '未启用')
if on:print('  最近状态    ',v.get('stage','等待新状态或自动重连')[:100])
lan=status(Path('/private/var/run/minigate-solo.lan')) if on else {}
if lan:
    print('  Mac 局域网  ',lan.get('mac','未知'))
    print('  Windows     ',lan.get('peer') or '等待已登记网卡',' · SSH 22 / VNC 5900')
if on and re.fullmatch(r'\d+\.\d+\.\d+',str(v.get('build',''))):
    print('  网关版本    ',v['build'])
    print('  出口核验    ','重试',v.get('probeRetries',0),'次，重试后取得有效结果',v.get('probeRecoveries',0),'次')
    print('  应用连接    ','建连前重试',v.get('dataConnectRetries',0),'次，最终失败',v.get('dataDialFailures',0),'次')
    try:
        notice=Path('/private/var/run/minigate-solo.recovery')
        info=notice.lstat()
        if info.st_uid==0 and stat.S_ISREG(info.st_mode) and not info.st_mode&0o022 and info.st_size<1024:
            detail=json.loads(notice.read_bytes())
            if ok and detail.get('instance')==v.get('instance') and detail.get('phase')=='restored':
                print('  最近恢复    ',round(detail['elapsed']/1000,1),'秒 · 本次服务中断',detail['count'],'次')
            elif not ok and detail.get('phase')=='checking':print('  最近恢复     等待本轮独立核验')
    except (OSError,ValueError,KeyError,TypeError):pass
    if ok and isinstance(v.get('ice'),dict):
        ice=v['ice']
        labels={'mdns':'仅 mDNS 名称','none':'观察期无候选'}
        state={'window':'3.2 秒结束时仍在收集','complete':'收集完成'}
        print('  WebRTC     ',labels.get(ice.get('candidate'),'缺证据'),'·',state.get(ice.get('state'),'未知'))
        print('  STUN 拒绝   ','发往公网',v.get('stun'),'自检',v.get('stunProbe'),'· 计入重传，不提供公网 UDP 转发')
        print('  检测路径    ','普通应用和检测通道已比对' if ice.get('path')=='native' else '启动时仅验证检测通道')
        print('  数据通道    ','SSH 握手',v.get('dataHandshakes'),'TCP 连接',v.get('tcp'))
    if v.get('dnsWarmRounds',0):
        print('  启动时解析  ',str(v.get('dnsWarmResolved',0))+' / 3','（本次放行初期的结果）')
        if 'dnsRefreshes' in v:print('  DNS 自修复  ','触发',v['dnsRefreshes'],'次，修复后复查通过',v.get('dnsRecoveries',0),'次')
route=cmd('/sbin/route','-n','get','1.1.1.1')
name=re.search(r'interface: ((?:en|utun)[0-9]+)',route)
print('  IPv4 路径   ',name[1] if name else '当前未确认')
print('  受控 DNS    ','启用' if '198.19.77.1' in cmd('/usr/sbin/scutil','--dns') else '未检测到')
s=cmd('/usr/bin/defaults','read','-g','AppleLanguages').strip('() \t\n').split(',')[0].strip(' "\n')
print('  首选语言（仅展示）',s if re.fullmatch(r'[A-Za-z-]{2,32}',s) else '未知')
print('  双机网关    ','已启用，不能与单机版并用' if Path('/Library/MiniGate/enabled').exists() else '未启用')
print('\n  本次没有切换网络、读取网站内容、打开钥匙串或关闭应用。')
print('  路径和状态来自本机快照。外网是否真正可用，以面板的最新核验为准。\n')
PY
