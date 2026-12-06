# v0.0.4-patch3（12-01 修复版）全新刷卡验证 runbook

> 目的：验证 12-01 修复版资产的**导航服务自启**在全新 TF 卡上真正生效——
> 这是升级包路线永远无法证明的事（升级包不抹 userdata，老卡上的启用设置
> 残留会让「自启」假绿，2026-12-01 事故的教训）。
> 全程约 40 分钟：下载校验 10 分钟 + 刷卡 15 分钟 + 首启 5 分钟 + 验收 10 分钟。

## 0. 前置警告

- **整卡会被抹掉**——用一张可牺牲的 TF 卡（≥32GB）。
- 验证产物依据：GitHub release `v0.0.4-patch3` 的 12-01 修复版附件
  （旧哈希 `ae63632a…`/`1620cf5e…` 的 11-30 版**不含**自启修复，勿用）。

## 1. 下载与校验（先核哈希，再刷卡）

从 https://github.com/leisurehuang/H700Android/releases/tag/v0.0.4-patch3 下载：

| 资产 | 用途 | SHA-256 前 8 位 |
| --- | --- | --- |
| `ROC_OS_ARM64_v0.0.4-patch3_community.img.gz`（588MB） | **本次验证用它**（整卡刷） | `b869355a` |
| `roc-update-patch3-corrected.zip`（504MB） | 备用（F 项升级链路，本次不必） | `3d6b22a3` |
| `sha256-20261201.txt` | 完整哈希清单 | — |

```bash
shasum -a 256 ROC_OS_ARM64_v0.0.4-patch3_community.img.gz
# 必须等于 b869355aa439cba9ae64f9e0074d041fcc682a99b1a8fd2177e8607c44c9f380
```

## 2. 刷卡

1. balenaEtcher：直接选 `.img.gz`（无需解压）→ 选 TF 卡 → Flash（10–20 分钟）。
2. 写完 macOS 会弹多个分区挂载（`special`/`env` 等）——**不要往卡里写任何
   文件**，全部弹出。
3. 卡插设备，开机。

## 3. 首启

1. **黑屏 2–3 分钟是正常的**（面板初始化 + dexpreopt 关闭后的首启编译）。
2. 出现**十二机型选择菜单** → 选 **RG35XX Plus**（方向键移动，A 确认）；
   面板参数写入 env，此后开机直达。
3. 进入桌面（AT4K）。之后几分钟系统仍在后台编译，操作卡顿属正常，插电等待。

## 4. 验收清单（只用物理按键；✓ 打勾）

| # | 操作 | 预期 | 证明什么 |
| --- | --- | --- | --- |
| A1 | 长按 Menu ≥2 秒 | **快捷设置面板弹出** | 自启核心证据 ①：服务已启用才会处理长按 |
| A2 | 打开设置 → 按 B | 返回上一层/退出 | 自启核心证据 ②：B 键返回 |
| A3 | 应用内单按 Menu | 回到桌面 | 自启核心证据 ③：Menu=HOME |
| B | 观察 + 按 Menu 回桌面 | 只有 AT4K 一个桌面，无第二个桌面候选 | 单 HOME（launcher3 已从镜像移除） |
| C | 设置 → WLAN | 开关不回弹；连 5G WPA2/WPA3 混合 AP 直连成功、能上网 | WiFi 三症状修复 + 5G 混合直连 |
| D | 设置 → 蓝牙 | 开关 ON、能扫描到周边设备 | BT 全栈 |
| E | 关机 → **按住 L1+R1** 开机 | 进 recovery 菜单，无卡 logo | recovery 注入点（TF1 检测后） |
| F（可选） | 升级包放 TF2 → recovery 安装 | 只写 system/vendor，数据保留，B 键仍工作 | 升级链路端到端 |

**判定：A1–A3 全过 = 12-01 修复对全新刷卡生效。** B–E 是回归确认。

## 5. adb 证据采集（可选；A1–A3 全过时不必做）

```bash
adb wait-for-device
adb shell settings get secure enabled_accessibility_services
#   应含 com.roc.rgsp.navtrial/.NavigationService
adb shell settings get secure accessibility_enabled          # 应为 1
adb shell ls -la /data/local/rgsp-navigation/                # 应有 complete-v1 标记
adb shell cat /data/local/rgsp-navigation/services.before    # 启用前状态留档
adb shell dumpsys package com.roc.rgsp.navtrial | grep -E "versionName|codePath"
```

## 6. 失败取证（A1–A3 任一失败时；别急着刷第二次）

```bash
adb root
adb shell getprop ro.product.device                          # 必须 rgsp
adb shell cat /system/bin/rgsp-navigation-defaults.sh | sed -n '10,18p'
#   守卫 case 行必须同时含 RGSPNavigation 与 ROCNavigation（12-01 修复点）
adb shell ls -la /system/app/ROCNavigation/                  # APK 必须在
adb shell ls -la /data/local/rgsp-navigation/                # 标记是否落盘
adb shell logcat -d | grep -iE "rgsp-navigation|navtrial" | tail -40
adb shell getprop | grep -i boot_completed
```

把以上输出原样带回，结合现象定位。

## 7. 已知限制（不是 bug，勿报障）

纯 WPA3-SAE 网络不可连（混合模式不受影响）；VPU 系统级硬解未接线；
OTG 主机模式未解；热重启后 SDIO 可能需物理关机复位；eng 变体含 adb root；
首启后数分钟卡顿。

## 8. 通过后的收尾

- 通知开发侧：release 页附「全新刷卡自启实测通过」注记，HANDOFF §4 该
  待办关闭。
- 本次验证用的卡可留作日常测试卡（它就是标准 release 内容）。
