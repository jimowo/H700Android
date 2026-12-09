# 换电脑后构建 H700 Patch5 user 镜像

要在新电脑继续维护同一套 ROM，最快的方式是迁移现有的 **H700-Build 虚拟磁盘**，再克隆代码、恢复两个挂载点。虚拟磁盘带走 Linux 工具链、Android 源码、增量编译缓存和签名身份。只有源码压缩包时，按文末的冷启动步骤准备。

本机核对值为 Windows x64、WSL 2、Ubuntu 24.04.5 amd64、systemd、用户 `lpf`、Python 3.12。实际使用的 WSL 版本是 3.0.5.0。项目从 D 盘调用 PowerShell 包装器，Android 源码与输出放在 Linux ext4。查看对应的[镜像发布版本](https://github.com/jimowo/H700Android/releases/tag/v0.0.4-patch5-user-bt-magisk31)。

## 一、旧电脑上准备迁移件

在没有构建任务时执行。下面假设 E 盘是你的私人迁移盘。先确认空间能容纳现有发行版和 Windows 侧制品，本机 Linux 文件系统已用约 148 GiB。

```powershell
wsl -l -v
New-Item -ItemType Directory -Force E:\H700-transfer | Out-Null
wsl --terminate H700-Build
wsl --export H700-Build E:\H700-transfer\H700-Build.vhdx --vhd
if ($LASTEXITCODE) { throw 'WSL 导出失败' }
(Get-FileHash E:\H700-transfer\H700-Build.vhdx -Algorithm SHA256).Hash |
    Set-Content E:\H700-transfer\H700-Build.vhdx.sha256
```

**虚拟磁盘含私钥，请作为私人备份保管。** 保留 Linux 中的 `/home/lpf/.roc-community-keys/v1`，包括 platform、releasekey、shared、media、networkstack 五套材料。若新生成密钥，升级已有卡时 Android 会面对另一套签名身份。本次蓝牙系统的平台证书 SHA-256 应为 `a26564dd255199da8bd375e760e0a67e2036dc976f70c3f4abfcbd85759f4fe2`。

Windows D 盘上的文件需单独复制。按用途选择：

| 用途 | 要带走的 Windows 文件 |
|---|---|
| 继续增量编译 Android | 代码可从 GitHub 克隆。Linux 源码、缓存和签名已包含在 VHDX 中 |
| 重新合成本次整卡 | `D:\WSL\H700-images\h700-004-user-patch5-magisk31\ROC_OS_ARM64_0.0.4_User_Patch5_StockMouse_Magisk31.img.gz`、`h700-patch5-recovery-sizefix\boot\boot-0.0.4-magisk31-v2.img`、`h700-patch5-user-bt-full-tf2\roc-update.zip`。后两项也在同一 H700-images 根目录 |
| 从原始输入重新准备环境或构建 recovery | H616 的 `android.tar.gz`、指定的 ROC OS 0.0.1 和 0.0.4 整卡、已核验的 patch5 社区镜像，以及本地 Magisk 31.1 APK 和匹配的 patched boot。参见[公共输入清单](../build-support/public/external-inputs.json) |

## 二、新电脑导入

管理员 PowerShell 启用 WSL。Windows 要求重启时先重启，然后继续。

```powershell
wsl --install --no-distribution
wsl --update
wsl --version
```

在日常使用的 Windows 账号下执行下列命令。导入目标应是空目录，`H700-Build` 名称应可用。保留迁移盘上的导出副本。

```powershell
$vhd = 'E:\H700-transfer\H700-Build.vhdx'
if ((Get-FileHash $vhd).Hash -ne (Get-Content "$vhd.sha256" -Raw).Trim()) {
    throw 'VHDX 校验失败'
}
New-Item -ItemType Directory -Force D:\WSL\H700-Build | Out-Null
wsl --import H700-Build D:\WSL\H700-Build $vhd --vhd
if ($LASTEXITCODE) { throw 'WSL 导入失败' }
wsl -l -v
git clone --branch codex/patch5-magisk31 https://github.com/jimowo/H700Android.git D:\demo\H700Android-patch5-magisk31
```

## 三、恢复工作树挂载并验收

用 PowerShell 打开一个 Linux 终端，构建期间保持这个终端打开：

```powershell
wsl -d H700-Build -u root
```

在该 **Linux bash** 中执行。旧环境用 OverlayFS 隔离补丁和旧缓存；WSL 重启后需重新挂载。只看到目录存在无法证明补丁层已挂上。

```bash
set -e
base=/home/lpf/roc-community-work/h700-004
stage=/home/lpf/roc-community-work/patch5-user-bt-test
for tree in android android-out; do
    test -d "$base/$tree"
    test -d "$stage/$tree-upper"
    test -d "$stage/$tree-work"
    mountpoint -q "$stage/$tree" || mount -t overlay overlay \
        -o "lowerdir=$base/$tree,upperdir=$stage/$tree-upper,workdir=$stage/$tree-work" "$stage/$tree"
    test "$(findmnt -T "$stage/$tree" -no FSTYPE)" = overlay
done
test "$(cat /proc/1/comm)" = systemd
test "$(findmnt -T /sys/fs/cgroup -no FSTYPE)" = cgroup2
test "$(findmnt -T /home/lpf -no FSTYPE)" = ext4
id lpf
python3 --version
df -h /home/lpf /mnt/d
repo=/mnt/d/demo/H700Android-patch5-magisk31
runuser -u lpf -- python3 -B "$repo/tools/public_build/record_build.py" \
    --source "$stage/android" --check-only
openssl x509 -in /home/lpf/.roc-community-keys/v1/platform.x509.pem -noout -sha256 -fingerprint
```

验收输出应含 `PREPARED_MANIFEST_AND_LISTED_SOURCE_FILES_MATCH_CURRENT_SOURCE`。若报告清单哈希或字节不符，先核对 Git 版本和挂载点。正式发布对应提交为 `a541726`。源码、镜像或输出目录若误放在 Windows 文件系统，大小写、权限和符号链接都可能影响构建。

## 四、从 Windows 启动编译

再开一个 PowerShell，进入仓库运行。第一条是预检，第二条才执行编译。

```powershell
Set-Location D:\demo\H700Android-patch5-magisk31
.\tools\build_h700_low_pressure.ps1 -Distro H700-Build -Targets H700Patch5User
.\tools\build_h700_low_pressure.ps1 -Distro H700-Build -Targets H700Patch5User -Execute
```

目标为 `roc_os_release_candidate-user`。包装器调用 systemd，将编译限定为总计一个核心、CPU 0–1、`-j1`、内存 6 GiB、交换 512 MiB 和 nice 19。WSL 至少要能调度 CPU 0 和 1，并给系统本身留出内存余量。Windows 包装器会检查至少 6 GiB 可用内存和 D 盘 40 GiB 可用空间；冷构建需要额外容纳几十 GB 源码和输出。日志在仓库的 `out/logs/build`。以 `LOW_PRESSURE_COMPLETE=` 和退出码 0 判断成功。

编译后的分区映像在 Linux 的 `$stage/android-out/target/product/roc_os_source64/`。保留完整缓存的本机增量构建曾用约 19 分钟，冷构建耗时取决于新电脑。单次 systemd 作业上限 3 小时；如因超时中止，保留输出后重新运行同一目标，可继续增量构建。

**生成 TF2 包**。先将旧输出目录归档到另一名称，包装器会保留已有制品，要求目标输出目录为空缺。运行：

```powershell
.\tools\build_h700_low_pressure.ps1 -Distro H700-Build -Targets H700Patch5UserTF2 -Execute
```

输出在 `D:\WSL\H700-images\h700-patch5-user-bt-full-tf2\`。检查 `roc-update.zip`、`SHA256SUMS` 和 `result.json`。签名验收会从实际 system 分区提取框架和蓝牙 APK，核对它们与本地 platform 证书一致。

**按本次发布的固定输入重新合成整卡**：

```powershell
$r = '/mnt/d/WSL/H700-images'
.\tools\build_h700_low_pressure.ps1 -Distro H700-Build -Targets H700CompleteCard -Execute `
  -BaseImage "$r/h700-004-user-patch5-magisk31/ROC_OS_ARM64_0.0.4_User_Patch5_StockMouse_Magisk31.img.gz" `
  -PatchedBoot "$r/h700-patch5-recovery-sizefix/boot/boot-0.0.4-magisk31-v2.img" `
  -Patch5Image "$r/h700-patch5-user-bt-full-tf2/roc-update.zip" `
  -OutputDirectory "$r/repacked/ROC_OS_0.0.4_Patch5_User_BT_Magisk31.img.gz"
```

此目标的 `-OutputDirectory` 实际接收完整输出文件名。整卡脚本锁定了本次实测 boot、原始 TF2 ZIP 和底包的哈希。重新编译的分区或重新压缩的 ZIP 可能有不同哈希，新版本需先验收并更新发布输入。仅需给掌机刷已发布版本时，可直接下载 Release 的整卡和 SHA256SUMS。

## 五、没有旧 VHDX 时从零准备

1. 安装 Ubuntu 24.04 amd64 的 WSL2 发行版，注册名设为 `H700-Build`，创建普通用户 `lpf`。在 `/etc/wsl.conf` 中配置 `[boot]` 下的 `systemd=true` 和 `[user]` 下的 `default=lpf`，从 PowerShell 执行 `wsl --terminate H700-Build` 后重新进入。
2. 依照[公共构建指南第 2 至 5 节](PUBLIC_BUILD.md)安装依赖、验证 H616 压缩包和 H700 0.0.1、提取输入并应用本分支的 source-manifest。该指南示例的仓库和路径需要替换为本页的仓库与布局。将 `WORK` 设为 `/home/lpf/roc-community-work/h700-004`，以 `lpf` 解压，使基础树位于 `$WORK/android`。密钥恢复到 `/home/lpf/.roc-community-keys/v1`；只有要建立独立签名身份时才生成新密钥。设备编译使用源码树自带的 JDK 和交叉工具链。
3. 以 `lpf` 执行下列命令，创建新的输出与挂载目录，再按第三节挂载：

   ```bash
   base=/home/lpf/roc-community-work/h700-004
   stage=/home/lpf/roc-community-work/patch5-user-bt-test
   mkdir -p "$base/android-out"
   for tree in android android-out; do
       mkdir -p "$stage/$tree" "$stage/$tree-upper" "$stage/$tree-work"
   done
   ```

4. 补齐 patch5 的四项二进制输入。本地发布构建使用 SHA-256 为 `07dbf5cf55d80dfb7a77a244f97be19a7ae1e8e2f4f671066ff5c14214d2e1e8` 的社区整卡。以该镜像中的 `/system/product/app/webview/webview.apk` 替换挂载树的 `external/chromium-webview/prebuilt/arm64/webview.apk`；从 vendor 分区的 `/lib64/` 提取 `libawh265soft.so`、`libawvp9soft.so`、`libawwmv12soft.so` 到挂载树的 `frameworks/av/media/libcedarc/library/androidq_64/`。下面命令在挂载完成后，以 `lpf` 在仓库根目录的 bash 执行，路径中无空格。解压使用普通稀疏文件。

   ```bash
   ( export PYTHONPATH="$PWD/tools:$PWD/tools/release"
     python3 -B - <<'PY'
import gzip, hashlib, subprocess, tempfile
from pathlib import Path
from h700_patch5_card import DONOR_SHA, extract
from verify_002 import RANGES
src = Path("/mnt/d/WSL/H700-images/leisure-patch5-inputs/patch5-complete.img.gz")
base = Path("/home/lpf/roc-community-work/patch5-user-bt-test/android")
with src.open("rb") as f:
    assert hashlib.file_digest(f, "sha256").hexdigest() == DONOR_SHA
with tempfile.TemporaryDirectory(dir="/home/lpf/roc-community-work") as tmp, gzip.open(src) as f:
    for part in ("system", "vendor"):
        offset, size = RANGES[part]
        f.seek(offset)
        raw = Path(tmp) / part
        extract(f, raw, size)
        files = {"/system/product/app/webview/webview.apk": "external/chromium-webview/prebuilt/arm64/webview.apk"}
        if part == "vendor":
            files = {"/lib64/"+n: "frameworks/av/media/libcedarc/library/androidq_64/"+n
                     for n in ("libawh265soft.so", "libawvp9soft.so", "libawwmv12soft.so")}
        for entry, dest in files.items():
            staged = (base / dest).with_suffix(".patch5-input")
            subprocess.run(["/usr/sbin/debugfs", "-R", f"dump {entry} {staged}", raw], check=True)
            assert staged.stat().st_size > 0
            staged.replace(base / dest)
PY
   )
   ```

5. 按第四节编译并检查产物。本次发布来自已有缓存的 WSL 构建。全新电脑的冷构建和导入过程尚未在第二台机器实测。
