# 为 ROC OS 0.0.4 封装 Magisk 31.1

本分支以 ROC OS 0.0.4 正式整卡镜像为底包，沿用原版十字键鼠标和面板选择器。封装器适配 H700 的两阶段启动流程，将 Magisk 集成到 boot，并把一次性安装脚本与官方 APK 加入初始 userdata。首次开机完成后，脚本通过 Android 包管理器将管理器安装至 /data/app，确认安装成功后自行移除。

## 准备三个输入文件

| 文件 | 获取方式 |
| --- | --- |
| `ROC_OS_ARM64_ver0.0.4.img.gz` | 下载正式版。压缩包 SHA-256 为 `4a4e9fd4e980b7d9effd3d23f4d423bedd8a615705de3175d6bb333b4df0e53e`。[ROC OS 下载与校验](PUBLIC_DOWNLOADS.md) |
| `Magisk-v31.1.apk` | 使用官方 v31.1 发布的 APK。SHA-256 为 `89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7`。[Magisk v31.1](https://github.com/topjohnwu/Magisk/releases/tag/v31.1) |
| Magisk 修补后的 boot | 用下面的方法从正式镜像提取 boot，再用掌机上的 Magisk 31.1 修补此文件。 |

在 WSL 中进入存放正式镜像的目录，运行以下命令提取原始 boot。输出文件约 64 MiB。

```bash
python3 - <<'PY'
import gzip
import hashlib

with gzip.open("ROC_OS_ARM64_ver0.0.4.img.gz", "rb") as image:
    image.seek(155189248)
    boot = image.read(67108864)
if hashlib.sha256(boot).hexdigest() != "67a2b4ecc731ccf8263990face53fdf5b0825e4f6f531162e77c7584dabbdfbb":
    raise SystemExit("boot 与 0.0.4 正式版不符")
with open("boot-stock-0.0.4.img", "xb") as output:
    output.write(boot)
PY
```

把这个 boot 文件复制到运行 ARM64 ROC OS 的目标掌机，打开 Magisk 31.1，使用 **安装 → 选择并修补一个文件**。校验器接受的配置为 `KEEPVERITY=true`、`KEEPFORCEENCRYPT=false`、`RECOVERYMODE=false`、`VENDORBOOT=false`，与此前在 RG34XX 上验证的配置一致。将生成的 `magisk_patched-*.img` 复制回电脑，下面的示例将它命名为 `magisk_patched.img`。[Magisk 官方文件修补说明](https://topjohnwu.github.io/Magisk/install.html)

## 在 WSL 中封装

在 Windows PowerShell 中从仓库根目录运行。示例将三个输入放在 Windows 的 `D:\H700`，参数使用相应的 WSL 绝对路径。请替换为自己的 WSL 发行版名称和文件位置。此入口使用 systemd 254 或更新版本、Linux 账号 `lpf`、Python 3.11+ 和 e2fsprogs。本项目的 WSL 环境使用 Ubuntu 24.04。

```powershell
.\tools\build_h700_low_pressure.ps1 -Execute -Distro H700-Build `
  -Targets H700Magisk31Card `
  -BaseImage /mnt/d/H700/ROC_OS_ARM64_ver0.0.4.img.gz `
  -MagiskApk /mnt/d/H700/Magisk-v31.1.apk `
  -PatchedBoot /mnt/d/H700/magisk_patched.img `
  -OutputDirectory /mnt/d/H700/output-magisk31
```

选用新的输出目录，并确保其父目录已存在。完成后，`card/` 下有整卡 `.img.gz`、`SHA256SUMS` 和校验记录 `result.json`。封装器读回整卡、比较分区与主备 GPT，并核对随附的管理器 APK。

## 首次使用 root

首次进入 Android 后等待 Magisk 图标出现，然后打开管理器，如首页提示完成环境设置，按提示重启。在 **超级用户 → ＋** 勾选需要 root 的应用。要给已授权的 USB 调试电脑使用 root，请勾选 **Shell**（`com.android.shell`），再从电脑执行 `adb shell su -c id`，返回 `uid=0(root)` 即为成功。每张新卡单独保存这些授权。[Magisk 31.1 授权变更](https://github.com/topjohnwu/Magisk/releases/tag/v31.1)
