# ROC OS 本地开发环境配置指南

> 基于 LPF970915/H700Android（0.0.3，2026-11-17）+ 作者公开构建指南整理

## 零、总体认知：你要管理的三块资产

| 资产 | 位置 | 状态 |
| --- | --- | --- |
| Git 修改层仓库（设备配置/构建工具/文档） | 已拉到 `~/Documents/35xx-plus/H700Android` | ✅ 建议先 fork 到自己 GitHub |
| 大文件三件套（网盘） | Mac 本地 | ⏳ android.tar.gz 22GB 未下；0.0.1.img.gz 591MB 未下；longan.tar.gz 1.4GB（内核路线才要） |
| x86_64 Linux 构建机 | 待定 | ❌ Mac(arm64) 不能直接编译 |

铁律：**Git 管差异，大文件走网盘/磁盘**（作者的原设计，别把几十 GB 提交进仓库）。

## 一、算力选择（按预算）

| 方案 | 成本 | 全量构建耗时 | 建议 |
| --- | --- | --- | --- |
| **云 x86 主机**（8-16核/32GB/≥250GB盘） | 约 1-3 元/小时，按次开关 | 2-4 小时 | ⭐ 推荐，编译完就关机 |
| 家里闲置 x86 电脑装 Ubuntu 24.04 | 免费 | 6-20 小时 | ⭐ 作者本人就是慢机耐心模式（-j1），完全可行 |
| Mac + Rosetta x86 容器（OrbStack/Docker Desktop VZ） | 免费 | 4-8 倍慢 | 实验性，可先用它跑通流程 |
| Mac + QEMU 纯模拟 | 免费 | 绝望 | ❌ 别 |

注意磁盘：源码树 48.4GB + 下载包 + 编译输出 + 整卡镜像 32.4GB → **预留 250GB**（支持稀疏文件的文件系统）。

## 一点五、Mac 本地方案（M4 / 16GB，已选定路线）

**架构**：OrbStack + `--platform linux/amd64` 容器（Rosetta 翻译 x86_64）+ 外置盘上的 ext4 镜像文件

```
外置盘 MORE (exFAT, 282GB 可用)
└── roc-build.ext4.img   ← 200GB 磁盘镜像文件（容器内 mkfs.ext4 + loop 挂载）
    ├── swapfile          ← 32GB（弥补 16GB 物理内存）
    ├── ccache/           ← 增量构建缓存
    └── work/             ← 源码树 + image-inputs + 输出
```

搭建命令序列：

```sh
# Mac 上
brew install orbstack
mkdir -p /Volumes/MORE/roc-build

# 起 x86_64 容器（privileged 允许 loop mount 和 swap）
docker run -it --privileged --platform linux/amd64 \
  -v /Volumes/MORE:/host ubuntu:24.04 bash

# 容器内：建 ext4 镜像并挂载
truncate -s 200G /host/roc-build/roc-build.ext4.img   # exFAT 不支持稀疏，实际占满 200G
mkfs.ext4 /host/roc-build/roc-build.ext4.img
mkdir -p /work && mount -o loop /host/roc-build/roc-build.ext4.img /work

# 32GB swap
fallocate -l 32G /work/swapfile && chmod 600 /work/swapfile && mkswap /work/swapfile && swapon /work/swapfile

# apt 依赖（见第二节清单）后，把 WORK=$WORK/work 跑标准流水线
```

**预期**：首次全量 15-30 小时（-j2 挂机）；日常增量 0.5-3 小时（ccache 加速）。

**注意**：
- exFAT 镜像实际占满 200GB（exFAT 无稀疏文件），MORE 上 22GB 安装包 + 200GB 镜像 + 原有数据 ≈ 顶格，解压完源码后可删安装包腾空间
- 构建期间**千万别碰/拔 MORE 盘**（USB 掉线 = 构建报废）
- OrbStack 设置里确认 Rosetta 已启用（默认开）
- 老工具链若在 Rosetta 下报怪错 → 换 QEMU 模式对比（更慢但兼容性更真）

## 二、构建机一次性初始化（Ubuntu 24.04，云主机/旧电脑路线用；Mac 路线则在上述容器内执行同一段）

```sh
sudo apt update
sudo apt install build-essential gcc-multilib g++-multilib bc bison flex gperf libtool \
  git curl rsync zip unzip xz-utils lzop m4 patch \
  libssl-dev libxml2-utils zlib1g-dev lib32z1-dev libncurses-dev \
  python3 openssl e2fsprogs util-linux sudo systemd qemu-user
# Python 需 3.11+；JDK/交叉编译器用源码包自带的
```

从 Mac 传输大文件（网盘只能客户端下载，在 Mac 下好再传）：

```sh
rsync -avP ~/Documents/35xx-plus/*.tar.gz ~/Documents/35xx-plus/*.img.gz user@构建机:~/roc-inputs/
```

## 三、首次构建流水线（按 docs/PUBLIC_BUILD.md）

```sh
git clone https://github.com/<你的fork>/H700Android.git && cd H700Android
WORK="$HOME/roc-community-work" && mkdir -p "$WORK"

# 1. 校验下载（大小+哈希，对照 build-support/public/external-inputs.json）
bash tools/public_build/run-limited.sh python3 tools/public_build/verify_downloads.py \
  --android ~/roc-inputs/android.tar.gz --image ~/roc-inputs/ROC_OS_ARM64_ver0.0.1.img.gz

# 2. 解压基础源码（45GB，耐心）
tar --no-same-owner -xzf ~/roc-inputs/android.tar.gz -C "$WORK"

# 3. 从 0.0.1 镜像提取启动资产（内核/DTB/bootloader/固件）
sudo -v
bash tools/public_build/run-limited.sh python3 tools/public_build/extract.py \
  --image ~/roc-inputs/ROC_OS_ARM64_ver0.0.1.img.gz --output "$WORK/image-inputs"

# 4. 生成自己的五组签名（仅首次，之后复用）
python3 tools/public_build/keys.py --output "$HOME/.roc-community-keys/v1"

# 5. 应用修改层（默认只列出计划）
python3 tools/public_build/prepare.py --source "$WORK/android" ...

# 6. 编译 + 整卡打包 → 产出自己的 .img.gz
#    （build.sh / pack.py，见 PUBLIC_BUILD.md 后续章节）
```

**⚡ 最重要的纪律：第一次什么都不改，跑通「构建→烧卡→开机」全流程**，再谈任何修改。自编镜像 ≠ 官方签名，哈希必然不同，这是正常的。

## 四、日常开发循环

```
改 overlay（device/roc/... 或你的新增）
  → prepare.py 重新应用
  → 增量编译 → pack.py
  → balenaEtcher 写到【专用开发卡】→ 实机测试
  → validate_manifest.py + test_public_build.py（仓库自带 11 项测试）必须过
```

作者工程纪律（进阶为上游贡献者的门槛）：
- 每处改动同步更新 `source-manifest.json` 与对应 docs 记录
- 新增 Android shell/init 文件用 LF 行尾；冻结快照保持原字节（含 CRLF）不动
- 失败证据和回滚输入保留到明确清理，不随手删
- 不上传镜像/私钥/原始设备日志

## 五、三条开发路线的位置（按你的兴趣排期）

| 路线 | 层 | 公开流水线覆盖 | 前置 |
| --- | --- | --- | --- |
| VPU 硬解（cedar OMX 组件加回） | 用户空间 | ✅ | 等 issue 回复 / 大包解压后定位组件 |
| 蓝牙（RTL8821CS 用户空间） | 用户空间 | ✅ | donor BT 组件定位（同理） |
| OTG（usbc0 角色切换） | 内核/DTB | ❌ 需 longan 内核树 | 单独的内核编译路线，后置 |

## 六、硬件清单

- **专用开发 TF 卡**（≥64GB，高速卡）——绝不用日用卡当实验品
- USB 读卡器（Mac 写卡用）
- （进阶）USB-TTL 串口线——作者调试启动级问题用；早期不需要

## 七、仓库自带实用工具（tools/ 目录，镜像手术无需第三方）

- `android_lp_extract.py` — super.img LP 分区提取
- `android_sparse_to_raw.py` — sparse 转 raw
- `android_bootimg.py` — boot.img 解包检查
- `fdt_dump_props.py` — 设备树属性查看（OTG 路线必备）
- `inspect_rgsp_apk.py` — APK 检查

## 八、下一步行动清单

1. Fork 仓库 → 把本地 clone 指向你的 fork（`git remote set-url origin ...`）
2. 开工大包下载（android.tar.gz + 0.0.1.img.gz）
3. 定构建机（云主机或旧电脑）
4. 首次无改动全流程跑通
5. 第一个改动：VPU（届时先在源码树里 `grep -r libOmxCore\|cedarx\|softwinner.*omx device/softwinner` 定位组件）
