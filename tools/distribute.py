#!/usr/bin/python3 -I
"""Assemble an allowlisted 4.7.4 fresh-install directory, never an installed Mac."""
from pathlib import Path
import runpy
import sys

TOOLS = Path(__file__).resolve().parent
SOURCE = TOOLS.parent
INSTALL = runpy.run_path(str(TOOLS / 'first-install.py'))
sha, require = INSTALL['sha'], INSTALL['require']

GUIDE = """MiniGate Solo 4.7.4 · Apple 芯片 Mac 新机测试包

准备
  先核对发布者另行提供的 ZIP SHA-256 和出处。本包采用本地临时签名，
  未经 Apple 公证。若系统阻止打开，请停止安装并向提供者索取可信版本。
  适用于 macOS 14 或更高版本的 Apple 芯片 Mac，需要本机管理员桌面、
  Apple 命令行工具。已安装的 Solo 不适用此包。仅使用定位时可直接选 2。
  配置网关还需官方 Claude.app、Wi-Fi、Automatic 网络位置和私有 IPv4 网段。
  安装前保存工作，退出 Claude，关闭其他 VPN 和网关。检查时间与时区，
  将自动设置时区关闭，手动选择与预期网络配置一致的时区。语言自行选择。
  拥有管理权限的专用 Linux 服务器应已绑定两条固定公网 IPv4，位于同一网卡。
  SSH 管理 IP 使用普通独立地址，另一条 IP 用于出网。SSH 端口为 22，需要支持
  密码登录和 TCP 转发。需要 root 或免交互 sudo、Python 3.8+、iproute2、systemd。
  请先核对可以通过云控制台救援。详细限制与恢复步骤见 SERVER.md。

连接检查
  主界面按 ⌘0 查看无线质量、安全日志、服务器安全、中断恢复、检查网页及复测默认浏览器 DNS。
  专用密钥要求在服务器和本机另行登记。通用新机向导仍使用初始密码配置。
  未登记的服务器不显示安全统计。请在确认密钥可用后再停用旧的登录方式。
  恢复直连前，先保存工作，检查无法自动识别的浏览器及其他程序。

安装与连接
  1. 完整解压，双击 first-install.command。只运行这个入口。
     输入 1 进入网络配置，或输入 2 先用定位隐私。两者均安装完整 Solo。
     再按终端提示输入本机管理员密码。输入时不回显。
     安装将建立工作区和本机服务，不会开启远程登录或屏幕共享。
  2. 选择 1 后进入“配置网络”（⌘9），默认首尔自动模式。填管理 IP、出口 IP、
     服务器账号和密码。Mac 登录密码只用于本机授权。服务器密码保存到系统钥匙串。
     请通过独立的云控制台核对 SSH 主机指纹。确认后会登录预检，并显示修改计划。
  3. 同意“授权配置并连接”会关闭直连、备份服务器路由、配置出口选源和双层防火墙。
     服务器其他服务可能中断。规则暂存前启动 180 秒回退计时器，未确认会尝试恢复。
     如果计划包含从系统软件源安装 nftables，已安装的软件包不会自动卸载。
     若规则已满足要求则只复核。旧版的手动模式仍可用，保存后另点连接。
     自动模式内置 KR 和 Asia/Seoul，须先在 Mac 设首尔时区。整机会禁止公网
     UDP、IPv6 和指定的旁路 DNS。通话、游戏、局域网服务可能不可用。
     等到 11 项全部通过且显示已连接，才代表本轮放行。⌘2 查看检查结果。
     语言只供显示。时区仍会核对。定位锁与网络检查独立。
  4. ⌘8 可查看整机定位状态。落锁会关闭 macOS 定位服务，开锁不会替你恢复授权。
     IP 地区、已有照片和“查找”网络请另行核对，详见 LOCATION.md。
  5. 文件保护在 ⌘7。按需选择目录并从面板受管启动应用。通过其他方式启动
     的进程可能不受这些规则约束。需要的系统权限请按本机提示逐项决定。

断开与恢复
  失败会保持阻断。要恢复直连，先保存工作，退出需要继续保护的应用，再点
  “断开并恢复直连”。系统将验证本机密码，检查并可能强制退出 Claude 相关
  窗口、进程和网页。ChatGPT 等其他程序请自行退出。面板不可用时可双击
  包内的 Disconnect.command，或打开 /Library/MiniGateSolo/Disconnect.command。
  请勿在连接时删除组件、覆盖应用或手动删掉系统服务。

只读检查
  在终端进入本目录，运行 /bin/zsh ./first-install.command --check 核对包体，
  或运行 /bin/zsh ./first-install.command --preflight 再检查新机条件。
  仅准备定位时使用 --preflight-privacy。上述检查不会安装服务或更改当前网络。安装包不含 Claude、机器配置、
  服务器账号、个人配对、个人证书、日志或供其他机器使用的已保存网络。
"""


def source_file(base, name):
    path = base / name
    require(path.resolve() == path, '不接受链接 · ' + name)
    return INSTALL['load_file'](path)


def assemble(stage):
    parts = {name: source_file(stage, name) for name in INSTALL['STAGE']}
    INSTALL['validate'](parts)
    for name in ('install.py', 'panel.py'):
        require(parts[name] == source_file(TOOLS, name), '构建与源码版本不同 · ' + name)
    for name in (INSTALL['PLIST'], 'Disconnect.command'):
        require(parts[name] == source_file(SOURCE / 'mac', name), '构建与源码版本不同 · ' + name)
    for name in INSTALL['RUNTIME']:
        if name.endswith(('.py', '.js', '.plist')) and '/' not in name:
            require(parts['Runtime/' + name] == source_file(SOURCE / 'mac', name), '请重新构建 · ' + name)
    parts['first-install.py'] = source_file(TOOLS, 'first-install.py')
    parts['README.txt'] = GUIDE.encode('utf8')
    parts['SERVER.md'] = source_file(SOURCE, 'SERVER.md')
    parts['THIRD_PARTY.md'] = source_file(SOURCE, 'THIRD_PARTY.md')
    parts['LOCATION.md'] = source_file(SOURCE, 'LOCATION.md')
    for path in sorted((SOURCE / 'licenses').rglob('*')):
        if path.name in ('LICENSE', 'LICENSE.txt', 'NOTICE'):
            key = path.relative_to(SOURCE).as_posix()
            parts[key] = source_file(SOURCE, key)
    require(INSTALL['REQUIRED'].issubset(parts), '新机分发文件不全')
    manifest = ''.join(sha(data) + '  ' + name + '\n' for name, data in sorted(parts.items())).encode('ascii')
    command = source_file(TOOLS, 'first-install.command')
    for marker, data in [(b'__SCRIPT_SHA__', parts['first-install.py']), (b'__MANIFEST_SHA__', manifest)]:
        require(command.count(marker) == 1, '安装入口缺少构建标记')
        command = command.replace(marker, sha(data).encode('ascii'))
    return parts, manifest, command


def main(stage, output):
    parts, manifest, command = assemble(stage)
    output.mkdir(parents=True, exist_ok=False)
    for name, data in sorted(parts.items()):
        path = output / name
        path.parent.mkdir(parents=True, exist_ok=True)
        executable = name.endswith('.command') or name in {'PanelActions'} | {'Runtime/' + x for x in INSTALL['EXECUTABLES']}
        INSTALL['put'](path, data, 0o755 if executable else 0o644)
    INSTALL['put'](output / 'SHA256SUMS', manifest)
    require(INSTALL['read_package'](output, sha(manifest)) == parts, '分发回读失败')
    # Install entry is written last. A partial copy cannot start an install.
    INSTALL['put'](output / 'first-install.command', command, 0o755)
    print('MiniGate Solo', INSTALL['VERSION'], '全新机器离线安装目录', output)
    print('分发文件数量', len(parts) + 2, 'SHA256SUMS', sha(manifest))


if __name__ == '__main__':
    if len(sys.argv) != 3:
        raise SystemExit('用法  /usr/bin/python3 -I tools/distribute.py 构建目录 新输出目录')
    main(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
