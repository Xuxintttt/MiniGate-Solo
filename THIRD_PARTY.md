# 依赖和资料

## 运行依赖


- [psutil 7.2.2](https://github.com/giampaolo/psutil/releases/tag/release-7.2.2) 直接用于进程身份、递归子进程、套接字、请求退出、等待和终止。参考项目的 [Kill process tree 示例](https://github.com/giampaolo/psutil/blob/release-7.2.2/docs/index.rst#kill-process-tree) 和 [wait_procs 实现](https://github.com/giampaolo/psutil/blob/release-7.2.2/psutil/__init__.py)。分发文件来自 [PyPI 的 macOS arm64 构建](https://pypi.org/project/psutil/7.2.2/#files)，SHA-256 为 `1a7b04c10f32cc88ab39cbf606e117fd74721c831c98a27dc04578deb0c16979`。许可见 licenses/psutil/LICENSE。
- Go 工具链使用 [Go 官方下载](https://go.dev/dl/) 的 1.27.5 版本。Mac 专用工具链在用户开发目录中，不更改系统 PATH。转发使用 gVisor、miekg/dns、Google B-tree 和 golang.org/x 库等。版本和摘要见 gateway/go.mod、gateway/go.sum 及 gateway/vendor/modules.txt。相关许可在 licenses 中。
- 单机版沿用原版的固定出口、IPv4 地址段数据、工作区、WebKit 校验和 PF 规则审计逻辑。数据说明和许可位于 gateway/exitpolicy 与 licenses/Cage-exitpolicy。未捆绑 Claude 桌面客户端。

## 接口和设计参考

- 使用 [Open Directory](https://developer.apple.com/documentation/opendirectory/odrecord/verifypassword(_:)) 对本次输入做当前账户校验。正常退出使用 [NSRunningApplication](https://developer.apple.com/documentation/appkit/nsrunningapplication/terminate())，之后重新检查进程。
- [chrome-control](https://github.com/bit2pixel/chrome-control) 展示了通过 JXA 定位 Chrome 标签页的思路。项目内的浏览器模块是按本机需求另写的域名匹配和短时复核逻辑，没有打包该工具。
- 参考了 [TaskExplorer](https://github.com/objective-see/TaskExplorer) 的进程及网络活动视角。未安装第三方系统扩展，也没有向第三方发送进程、网址或样本。
- 旧版的设计参考包括 [NetGuard](https://github.com/fenghualu-bb/netguard/tree/5bcbef89c7d73dcaf148d4f5d45c0422ae40286d/macos)、[Airtight](https://github.com/AresWei/airtight/tree/0535e8066204ae0ce58a1dbdb8d1c402b474247c) 和 [Claude Mac Isolation](https://github.com/pbq20070326-art/claude-mac-isolation/tree/9dce9787b8600fb992f82ef5bb6e3afe485b8764)。保留原版相关说明和许可证，不执行上述项目的安装器。

4.0.0 提供 Apple 芯片 Mac 本机测试构建。发行包中的第三方材料各自适用其原有许可。

## 定位隐私参考资料

[macOS Security Compliance Project](https://github.com/usnistgov/macos_security/blob/main/src/mscp/data/rules/system_settings/system_settings_location_services_disable.yaml) 提供关闭整机定位服务的规则。Solo 在本地独立实现受限操作和核验，不下载或运行第三方脚本。系统设置入口参考 [macOS Settings URLs](https://github.com/ssbozy/macos-settings-urls)。
