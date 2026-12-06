# 工作区灾备与源码主权

> 回答一个问题：「Android 源码能不能托管到 GitHub？」——**修改已经托管，整树无需托管。**

## 三层架构（现行）

| 层 | 载体 | 体积 | 状态 |
| --- | --- | --- | --- |
| 基础源码 | `android.tar.gz`（sha256 锚定于 `build-support/public/external-inputs.json`） | ~22 GiB | 作者网盘 + 本地外置盘 |
| 全部修改 | 本仓库：`build-support/public/overlay/`（repository 类输入）+ `source-manifest.json`（全量哈希锁） | ~57 MiB | GitHub |
| 工作树 `/work/android` | 由上两层经 `prepare.py` 确定性重建 | ~53 GiB / 76.5 万文件 | 可再生的构建产物 |

整树托管不可行的硬限制：GitHub 单文件 100 MiB、仓库软上限 ~5 GiB、单次推送 >2 GiB 失败。AOSP 官方同样只镜像 git 项目、不托管 prebuilts 大物料。

## 新机器五步重建

```sh
# 1. 取回全部修改
git clone git@github.com:leisurehuang/H700Android.git

# 2. 下载基础物料并核对 sha256（链接见 docs/PUBLIC_DOWNLOADS.md）
#    android.tar.gz / longan.tar.gz / ROC_OS_ARM64_ver0.0.1.img.gz / ver0.0.4.img.gz

# 3. 解压 android.tar.gz 与 longan.tar.gz 至 /work 并排放；
#    按 docs/PUBLIC_BUILD.md 完成 0.0.1 参考镜像抽取（生成 extraction.json）

# 4. 生成签名密钥（tools/public_build/keys.py），随后应用 overlay
python3 tools/public_build/prepare.py \
    --source /work/android --inputs <inputs-dir> --keys <keys-dir> --apply

# 5. 构建与打包（参数实录见 docs/ROSETTA_BUILD_20261125.md）
bash tools/public_build/build.sh /work/android /work/android-out
python3 tools/public_build/pack.py --inputs <inputs-dir> \
    --product /work/android-out/target/product/roc_os_source64 --output <out-dir>
```

## 漂移守卫（日常一秒体检）

```sh
python3 tools/public_build/verify_tree.py --source /work/android
# 权限位漂移（容器 umask 0666 所致）可一键修复：
python3 tools/public_build/verify_tree.py --source /work/android --fix-modes
```

树内任何一处修改若未同步 overlay + manifest（三层锁），此命令立即报出
`HASH <path>`——这是灾备可用性的前提，建议每次大改后跑一遍。

## 可选快照（省时间，不保源码）

灾备重建的真实代价是 12–20 小时重编（源码本身零损失）。若想省掉：
定期把 `/work/ccache` 与 `/work/android-out` 打包存外置盘或云盘即可；
体积大（数十 GiB），按需决定，不强制。

## 一键发布（2026-12-01 起）

日常发布不再手工串联各步骤，统一走：

```
/Volumes/MORE/roc-build/release.sh              # 全流程：构建→回执→打包→zip→拉回
/Volumes/MORE/roc-build/release.sh --doctor     # 只跑预检（发布前健康检查）
/Volumes/MORE/roc-build/release.sh --upload     # 预检→打包→拉回→上传 release
/Volumes/MORE/roc-build/release.sh --skip-build # 跳过构建（源码未变时）
```

canonical 实现随仓库：`tools/release/release_rg35xxplus.sh`（Mac 侧驱动容器）+
`tools/public_build/manifest_tool.py`（manifest 唯一合法写入口）。

预检（doctor）覆盖历史上踩过的全部坑：/work loop 挂载、残留构建进程与
锁、磁盘余量（稀疏感知）、0.0.4 官方镜像与打包输入存在性、私钥符号链接、
**manifest↔源码树逐文件漂移**、prepare.json 绑定一致性。任何一项不过即
拒绝发布——本页其余小节就是这些坑的修复手册。
