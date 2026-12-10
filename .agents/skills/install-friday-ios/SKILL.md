---
name: install-friday-ios
description: Build, sign, and install the Friday iOS app (FridayPersonal) onto a connected physical iPhone from any worktree. Use when the user asks to install Friday to iOS or their phone (e.g., "安装到 iOS", "安转到ios", "装到手机上", "装到 iPhone Air", "install to iOS"). Never launches the iOS Simulator.
---

# Install Friday to iOS

从当前仓库（或任意 worktree）编译签名并覆盖安装 Friday iOS 应用到已配对的物理 iPhone。

## 硬性约束

- **绝不启动 iOS 模拟器**：只安装到物理真机（`reality == "physical"`）。
- **绝不泄露或提交本地签名配置**：`apps/ios/FridayPersonal.local.xcconfig` 已在 `.gitignore` 中，脚本会自动从主 worktree 复制（权限 `0600`），禁止打印其内容或将其加入 Git。
- **默认目标设备**：默认直接安装到名称匹配 `iPhone Duo` 的真机；只有用户明确点名其他设备（如 `iPhone Air`）或默认设备不在线时，才切换或询问设备。

## 执行步骤

直接运行随 Skill 提供的脚本（位于当前仓库根目录）：

```bash
# 默认安装到 iPhone Duo（FridayPersonal / Debug）
node .agents/skills/install-friday-ios/scripts/install-ios.mjs

# 用户明确点名其他设备时（按名称关键词或 UDID 匹配）
node .agents/skills/install-friday-ios/scripts/install-ios.mjs --device "iPhone Air"

# 仅查看当前可用物理真机（默认设备离线时用于确认）
node .agents/skills/install-friday-ios/scripts/install-ios.mjs --list

# 可选：指定 Release 配置或切换 Scheme
node .agents/skills/install-friday-ios/scripts/install-ios.mjs --configuration Release --scheme FridayPersonal
```

## 异常处理

- **默认设备 `iPhone Duo` 不在线**：脚本会返回非零码并列出当前在线的其他真机；此时询问用户要安装到哪台在线设备，再带 `--device "<名称>"` 重新执行。
- **所有真机均离线**：提示用户解锁手机并连接数据线（或确保与 Mac 在同一局域网并开启开发者模式）后重试。
- **缺少 `FridayPersonal.local.xcconfig`**：若当前 worktree 与所有已知 worktree 均无此文件，提示用户按 `README.md` 在 `apps/ios/FridayPersonal.local.xcconfig` 中配置 `DEVELOPMENT_TEAM` 与 `FRIDAY_BUNDLE_PREFIX`。
- **签名 / Provisioning 失败**：检查手机是否已解锁、Xcode 登录账号是否有效，以及首次安装后是否需要在手机「设置 → 通用 → VPN 与设备管理」信任开发者证书。

安装完成后，运行 `git status -s` 确认工作区干净，简明告知用户已安装到的设备名称即可。
