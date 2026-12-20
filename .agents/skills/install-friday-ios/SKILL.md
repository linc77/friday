---
name: install-friday-ios
description: 交付 Friday iOS。用户说“装到手机”“安装到 iOS”“发更新”“远程更新”或要求上传 TestFlight 时，默认走 TestFlight 内部测试。明确要求本地直装或真机调试时才覆盖安装。也适用于核对 iPhone 上的版本。普通代码改动不触发发布。
---

# Friday iOS 安装与更新

在用户指定的 worktree 根目录执行。先检查 `git status -sb`，确认本次交付的代码范围。脚本复用本机未入库的 `apps/ios/FridayPersonal.local.xcconfig`，缺失时尝试从其他 worktree 复制，权限为 `0600`。不要打印或提交签名配置、日志或归档。任何路径都不启动模拟器。

## 默认交付到 TestFlight

1. 打开 [FridayPersonal 的 TestFlight](https://appstoreconnect.apple.com/apps/6848564567/testflight)，核对应用和内部组 `Friday Internal`。保持仅本人测试、自动分发，未经要求不新增测试员、不提交 App Store。无需连接手机、Tailscale 或临时下载链接。
2. 从 **Build Uploads** 确认当前版本和已使用的构建号，包括处理中与失败的记录。沿用当前版本，除非用户指定新版本。自行选取比已使用的最大整数更大的构建号，避免跨 worktree 重号。下例数字仅作演示，每次按实际情况替换。
3. 用户明确要求安装或发更新时执行上传命令。仅要求构建时去掉 `--upload`，只预览时改用 `--dry-run`。无参只显示帮助。

```bash
node .agents/skills/install-friday-ios/scripts/install-ios.mjs --version 0.1.1 --build 5 --upload
```

脚本使用 `FridayPersonal` Release 和现有的 `.standalone` 标识，在 `dist/` 生成独立的归档、权限说明和导出配置，校验签名、团队、标识与版本后仅上传内部测试。若健康数据写入行为或加密依赖改变，发布前重新核对用途说明和加密声明。

4. 区分“上传完成”“可测试”和“手机已安装”。上传后检查对应版本和构建号的处理结果、内部组分配及测试员状态。若仍在处理就等待并刷新。若自动分发完成前组内为空，先等处理结束，再按需将已通过的构建加入已有内部组。回报实际状态、版本号和构建号。首次使用由本人在 iPhone 上接受邀请，后续在 TestFlight 更新或开启自动更新。
5. 若登录过期，让用户在 Apple 页面完成验证。若上传超时或结果不明，先查 App Store Connect 同一构建号，禁止盲目重传。若被拒绝，核对日志、修复原因并分配新构建号。任何失败都不自动回退到本地直装或公网分发。

## 本地直装和只读检查

直装会替换同标识的 TestFlight 版。仅在用户明确要求本地安装或真机调试时使用 `--local`，保留原 App 数据，不预先卸载。默认设备为 iPhone Duo，默认配置为 Debug，支持 `--configuration Release`。只对用户点名的其他设备使用 `--device`。目标离线时报告情况，不自动切换到其他手机。

```bash
node .agents/skills/install-friday-ios/scripts/install-ios.mjs --list
node .agents/skills/install-friday-ios/scripts/install-ios.mjs --local
node .agents/skills/install-friday-ios/scripts/install-ios.mjs --local --device "iPhone Air"
```

只问“是否更新成功”时不要安装。在线真机可用以下命令读取 Friday 的版本号与构建号，和目标构建对照。设备离线时只能核实 TestFlight 分发状态，不能据此断定手机已更新。

```bash
xcrun devicectl device info apps --device "Linc的iPhone Duo" --include-default-apps --search Friday
```
