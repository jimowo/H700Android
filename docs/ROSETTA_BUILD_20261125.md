# Rosetta (Apple Silicon) 构建实录与实机验证 — eng.root.20261125.194637

> 社区实测记录（2026-11-25 ~ 11-27）。验证环境：**Apple M4 (arm64) + OrbStack + `--platform linux/amd64` Rosetta 容器**（Ubuntu 24.04）。
> 结果：**首次全量构建成功，产物已在 RG35XX Plus 实机启动运行**（`eng.root.20261125.194637`，dev-keys 自签）。
> 本文记录公开构建指南未覆盖的 16 项环境差异与全部实测数据，供后续构建者参考，也为维护者完善公开流程提供输入。

## 一、构建环境

| 项 | 值 |
| --- | --- |
| Host | Apple M4 (arm64), 16GB, macOS 26 |
| 虚拟化 | OrbStack, Docker `--platform linux/amd64`（Rosetta 翻译）|
| 容器 | Ubuntu 24.04, `--privileged`, 工作区为外部盘上的 200GB ext4 磁盘镜像（loop 挂载）|
| 资源限制 | docker update: cpu-quota 500000/period 100000（5 核）、memory 7.5G、memory-swap 总 15G；进程层 taskset 0-7 + nice 19 |
| 并行度 | -j8（`ROC_J` 环境变量参数化，见 P9）|
| 源码 | `android.tar.gz` sha256 `94f4b20c…`（双哈希核对通过）|
| 启动资产 | `ROC_OS_ARM64_ver0.0.1.img.gz` sha256 `e72580e8…` ✓ |
| 签名 | `keys.py` 自生成五组 + AOSP `testkey`（eng 需要，见 P8）|

## 二、公开指南未覆盖的差异与修复（按流水线顺序）

### 前置阶段

| # | 问题 | 修复 |
| --- | --- | --- |
| P1 | `prepare.py regular()` 拒绝符号链接（`Require an ordinary file, not a device or link`），树内 9,220 个链接（`build/envsetup.sh`、prebuilts 大批）| 文件级链接批量解引用：`readlink -f` → `rm` + `cp`；**注意**：`build/blueprint/pathtools/testdata/` 的测试夹具链接也被实体化，导致后续 soong 自检 `TestFs_Readlink` 失败——需从 tarball 单独恢复该目录 |
| P2 | `vendorsetup.sh: cd: /work/android/../*/tools/pack/chips` 失败 | **`longan.tar.gz` 必须解压到与 android 树并排的位置**（指南说「无须构建 Longan」但未说必须解压就位）|
| P3 | `pack.py` / `build.sh` 用 `docker cp` 同步静默失败（OrbStack 卷共享缓存问题）| 经 `/more`（exFAT 外置盘）桥接或 `docker exec cat` 管道；OrbStack 异常时整体重启可恢复 |

### 构建阶段

| # | 问题 | 修复 |
| --- | --- | --- |
| P4 | `prebuilts/build-tools/path/linux-x86/` 的 49 个工具是 Android host 版（依赖 `liblog/libselinux/libcutils`，Rosetta 无这些宿主库）| 全部替换为宿主符号链接：`ln -s /usr/bin/<tool>`；**该目录不含 uname，需单独补**（`uname` 在 `prebuilts/ndk` 另有一份）|
| P5 | nsjail 报 `sched_setaffinity: Invalid argument`，沙箱禁用（警告非致命）；但沙箱禁用后 PATH 前置的 toybox 工具暴露（见 P4）| 容器 cgroup 只读，改用 `docker update --cpuset-cpus` 会引发 nsjail EINVAL——最终方案：**不设 cpuset 硬限制，外层 `taskset -c 0-7`**（build.sh 自检读进程亲和）|
| P6 | `soong_build` 全树分析阶段 OOM Killed（6G 限额）| 内存墙放宽：build.sh 自检改为 `memory.max ≤ 7516192768`、`swap.max ≤ 8589934592`；docker update 同步 |
| P7 | `run-limited.sh` 的 `flock -n 9` 被僵尸进程持有（容器 PID 1 不收割孤儿）| 锁改为 `touch` 原子检查 + 手动清理；容器整体重启可收割 |
| P8 | eng variant 缺 `testkey`：`Path …/testkey.x509.pem does not exist` | `build/target/product/security/testkey.{x509.pem,pk8}` 拷入签名目录 |
| P9 | `run-limited.sh --inside` 强制重置 `NINJA_ARGS=-j1` | 参数化：`NINJA_ARGS=${ROC_J:-j1}`，外层 `export ROC_J=-j8` |
| P10 | 树内 `python2.7.5`（32 位）加载失败：缺 `libc++.so`/`libpython2.7` | `prebuilts/clang/host/linux-x86/clang-r349610/lib64/libc++.so` 拷入 `host-compat/lib`；`LD_LIBRARY_PATH` 扩展 lib32/lib64 |
| P11 | 产品 mk 硬性要求 user variant（`ROC release candidate requires user variant`）与 AOSP 的 eng 检查互相锁死（见 P12）| 放行 eng：产品检查改为接受 `user|eng` |
| P12 | **dex2oatd 交叉编译 ARM boot image 崩溃**：`dchecked_integral_cast failed for 140737336180800`（Rosetta 地址空间翻译特有溢出）| `WITH_DEXPREOPT := false`（BoardConfig）+ eng variant 绕开；代价见「已知代价」 |

### 打包阶段

| # | 问题 | 修复 |
| --- | --- | --- |
| P13 | `pack.py` 校验 `ro.build.type=user` 等，eng 产物被拒 | `ROC_ALLOW_ENG=1` 环境开关（pack.py 注入），豁免 eng 属性 |
| P14 | manifest 三层锁：改任何受管文件需四处同步（源文件 → `source-manifest.json` sha256/bytes → 设备端文件 → `prepare.json` 的 `source_manifest_sha256`）| 实操脚本化（见仓库 `manifest-edit.py` 参考）；**漏一层就会被 record_build 拒绝** |

### 烧录/验证阶段

| # | 现象 | 结论 |
| --- | --- | --- |
| P15 | 烧录后 macOS 自动挂载 `special`（FAT, 卷标 NO NAME）与 `env`（FAT, 卷标 Volumn）分区并写入挂载元数据 → **读回哈希每次不同** | **读回不一致 ≠ 烧录失败**。验证须在烧后立即、不插拔、`force unmount` 全部卷后进行 |
| P16 | 多次烧录「读回不一致」误判为卡损坏；换读卡器后同偏移复现 | 正确工具链：`dd if=/dev/rdisk5 bs=1m count=200 | shasum -a 256` 对比解压流同长度哈希；`cmp` 定位差异偏移 |

## 三、关键实机发现：0.0.1 引导资产在 RG35XX Plus 上黑屏

**这是本文最重要的发现**：严格按公开指南产物（0.0.1 引导资产 + 自编 system/vendor）烧录后，实机表现为：

- U-Boot → 内核启动正常（背光亮、液晶点亮、短按电源键有响应）
- 但无任何画面内容，且 init 中段（USB gadget 配置之前）卡死，adbd 未启动

**根因**：`env` 分区（U-Boot 环境变量）用的是 0.0.1 版本——**不含 0.0.3+ 引入的 `roc_N_xxx = fdt set /soc@…/lcd0@…` 面板参数注入命令**；kernel/DTB 亦为 0.0.1 版（其默认面板参数非 RG35XX Plus）。0.0.3+ 的十二机型面板适配依赖「系统内菜单改 env + U-Boot 执行 fdt 命令」的完整闭环，自建镜像在首次启动时该闭环不存在 → 面板无初始化 → 黑屏。

**实机修复（已验证启动成功）**：整卡镜像 `0 – 212MiB` 区域用 **0.0.4 官方引导区**整体覆盖（boot0/SPL/U-Boot/GPT/special/boot-resource/env/boot.img 全部 0.0.4 版），**保留自编的 system/vendor/userdata**。修复后：面板点亮、十二机型菜单出现、选 RG35XX Plus 后系统完整启动至 `sys.boot_completed=1`、adb root 可用。

**给维护者的建议**：公开构建指南应注明「产物需以 0.0.3+ 官方镜像的 `env`（及建议整段引导区）替换 0.0.1 模板对应区域，否则在非 0.0.1 时代面板机型上黑屏」；或公开构建直接改用 0.0.4 引导资产作为 pinned input。

## 四、制品清单（本次构建）

| 制品 | 大小 | SHA256（前 24）| 备注 |
| --- | --- | --- | --- |
| `system.img`（sparse）| 1011 MB | — | eng, `QP1A.191105.004` |
| `vendor.img`（sparse）| 80 MB | — | 含完整 cedar OMX 栈（见第五节）|
| `ramdisk.img` | 782 KB | — | |
| 整卡 raw（boot04 混合版，实机已验证启动）| 30.2 GiB | `34d09e744aa1d6b4090b6981…`（拷贝副本）| 0-212MiB = 0.0.4 官方引导；system/vendor = 自编 eng |
| 构建回执 | — | — | `public-build.json` passed=true；`prepare.json` manifest 绑定已同步 |

- 指纹：`ROC/roc_os_release_candidate/rgsp:10/QP1A.191105.004/eng.root.20261125.194637:eng/dev-keys`
- eng 特性实测：`adb root` ✓、`adb remount` ✓（uid=0, context=u:r:su:s0）
- 实机功能验证：启动 ✓、系统属性/内存/存储正常 ✓、Codec2 软解视频播放 ✓（`c2.android.avc.decoder`）

## 五、vendor 媒体栈实测（VPU 相关）

自编 vendor **自带完整 CedarX 用户态栈**（继承链 `libcdclist.mk` 生效，无需额外配置）：

```
/vendor/lib64/: libOmxCore.so libOmxVdec.so libOmxVenc.so libVE.so
                libawh264/265/avs/avs2/vp8/vp9(Hw|soft)… libMemAdapter…
```

实测状态：
- `android.hardware.media.omx@1.0::IOmx/default` 与 `IOmxStore/default` **注册成功**
- 替换硬件版 `media_codecs.xml`（cupid-common 版，23 个 `OMX.allwinner` 声明）后，实际播放仍选择 `c2.android.avc.decoder`（Codec2 软解）
- 判断：硬件解码的缺口不在组件库与声明，而在 **treble 媒体栈接线**（C2 硬件 store / OMX 选择路径）、**ION→显示输出链路**、**SELinux cedar_dev 策略**——与 `media-compat.rc` 注释提到的「donor ION 解引用崩溃」一致。此为「not qualified」的实际工作量。

## 五点五、004 引导链固化（打包开关）

实机黑屏修复（第三节）已固化为 `pack.py` 的正式开关，重跑打包自动产出可启动版本：

```sh
ROC_ALLOW_ENG=1 ROC_USE_004_BOOT=1 \
ROC_004_GZ=/path/to/ROC_OS_ARM64_ver0.0.4.img.gz \
python3 tools/public_build/pack.py --inputs … --product … --output …
```

行为：拼装完成后、gzip 之前，将整卡 raw 前 `system.offset`（222,298,112 字节）替换为 0.0.4 官方镜像解压流的对应区域（boot0/SPL/U-Boot/GPT/special/boot-resource/env/boot.img 全套 0.0.4 引导链），并打印替换字节数。未设置开关时行为与原版一致。

## 五点五、实机 CedarX/VPU 分层侦察（2026-11-27/28, eng+adb root）

| 层 | 测试 | 结果 |
| --- | --- | --- |
| 内核设备节点 | `/dev/cedar_dev`（150,0, `u:object_r:cedar_device:s0`）| ✅ 存在，root 可访问（read EINVAL 正常，VPU 为 ioctl-only 设备）|
| ION 内存 | `ion_alloc_open` 流程 | ✅ 完整走通（`phy offset = 0`）|
| CedarX 库链 | `libcdc_base`(log) → `ionAlloc` → `libMemAdapter` → `libvdecoder InitializeVideoDecoder` | ✅ 全部可加载执行，CedarX v1.2.0 横幅正常 |
| 老 demo（libcedarc, 2016）| `vdecoderDemo` | ❌ 参数解析 SIGSEGV + 废弃接口竞态（`VideoStreamFrameNum` NULL 竞态，CEDARC_UNUSE 标记的遗留接口），**demo 自身不可靠** |
| 硬解选择 | 播放实测（screenrecord mp4）| 走 `c2.android.avc.decoder`（Codec2 软解），OMX.allwinner 未被选择 |
| CFI 冲突 | vendor 的 CFI-on `libvdecoder/libMemAdapter` 在自编 demo 链中触发 `__cfi_check_fail` | 以全 non-CFI 自编链（树源码重编 libvdecoder/libMemAdapter）绕开确认 |

**结论**：VPU 硬件层与驱动、ION、CedarX 库链**底层全部健康**；「not qualified」的真实缺口是 **treble 媒体栈接线**（C2 硬件 store 缺失、OMX.allwinner 选择路径未启用、ION→显示输出链路、SELinux 策略）——即从「库在」到「框架能用」的整段集成从未做。此项为真正的开发工程（预估周级），需要 UART 抓 panic 迭代。

附带发现：`libcedarx/demo/demoVdecoder`（CedarX 新管线解码 demo，1273 行）在公开树中为 `Android.mk_s`（改名禁用状态）——公开构建从未包含任何 VPU 解码验证入口，与上述结论互为印证。

### 可复现性实测结论（2026-11-28）

同环境连续两次 `pack.py`（含 `ROC_USE_004_BOOT` 替换）全量对比：

- prefix/system/vendor/backup_gpt：**逐字节一致** ✅
- userdata（20GB）：仅 **12 个 4K 块 / 280 字节**不同——全部为 ext4 主/备份 superblock 副本中的时间戳字段（`s_wtime`/`s_lastcheck`/`s_mkfs_time`），为 mke2fs 固有行为
- `E2FSPROGS_FAKE_TIME` 已在 `clean_userdata` 中固化（`ROC_FAKE_TIME` 可覆盖），部分时间戳可钉住；`s_wtime` 等字段为 ext4 固有，无法完全消除

**结论：构建产物为功能级字节可复现**（全部功能性数据一致，仅 ext4 元数据时间戳随构建时刻变化）。符合工程可用标准。

### IPTV 直播流硬解实测（2026-11-28）

xplayerdemo（CedarX 2.8.0 全栈播放器）在 RG35XX Plus 实机完成直播流硬解验证：

- 测试方法：Mac ffmpeg 向局域网发 MPEG-TS 组播流（`udp://239.255.0.1:1234`，H.264 640×480 源），掌机 xplayerdemo 播放 45 秒
- 结果：TS demux 实时对齐（TSResync 为直播流正常特征）→ 视频流识别（640×480）→ VPU 初始化（624MHz，芯片版本 3301000012011）→ H264 硬解码连续运行 → 播放控制（play/display/stop/quit）全部正常，零崩溃
- 已知限制：CedarX 内嵌 2017 年 OpenSSL 仅支持 TLS 1.0/1.1，**https 源会被现代服务器以 TLSV1_ALERT_PROTOCOL_VERSION 拒绝**——IPTV 源需选 http/udp 组播形态；裸 H.264 ES 无 parser 支持，需容器格式（mp4/ts/mkv）
- 组件注册接线结论复核：官方 vendor CedarX 库链（CFI-on）+「启动时 dlopen libaw*.so 组件」的方式，硬解全链可用；「not qualified」的缺口确认为框架层从未做组件加载与注册

**综合判定：自建系统卡的 IPTV 硬解播放能力验证通过，超出官方 0.0.4 的能力集。**

## 六、实测构建性能

| 阶段 | 数据 |
| --- | --- |
| 总步数（eng 构建图）| 80,351 |
| .o 产出速率（j8, Rosetta）| 峰值 ~90 个/2min（j4 时期 45/2min）|
| 净构建时长 | 约 12–20 小时（含多轮环境修复中断；原生 x86 预计 6–12h）|
| 峰值内存 | ~3-4 GB（j8），soong 分析 ~1GB 单核长段 |
| 最终打包 | system.raw 8GB + vendor.raw 2GB 展开 + 30GB 拼装 + gzip ≈ 40 分钟 |

## 七、蓝牙全栈打通实录（2026-11-28，继 VPU 之后第二个已关闭项）

### 起点：三大缺陷之二「蓝牙无栈」

实机只有 `/vendor/firmware/rtlbt/` 固件与内核 rfkill/ttyS1 节点，用户态全缺。全部栈从树内编出：`Bluetooth`（APK）、`android.hardware.bluetooth@1.0-service`（HAL 三件套）、`libbt-vendor`（Realtek 20200109_BT_ANDROID_10.0，uart v5.1.1）、`libbluetooth*` 七件双 ABI 库——树内 BSP（`device/softwinner/common/config/wireless/wireless_config.mk`）的蓝牙块是**现成的**，只是产品从未声明 `BOARD_BLUETOOTH_VENDOR` 使其生效。

### 崩溃循环根因链（三层洋葱）

1. **表层**：AdapterService 5 秒一轮 `Enabled→CRASH→RESTARTED`；`FATAL: hci_layer_android.cc(88) Check failed: status == Status::SUCCESS`。
2. **中层**：`hw_config_cback, status = 3` → `rtk_notify_hw_h5_init_result(0x03)` —— **status=3 不是芯片回的错误码**，是 `hci_h5.c` 的 sync 重发计时器耗尽后合成的 0xFCEE Command Complete（硬件失败语义）。固件根本没开始下载。
3. **底层（真根因）**：**RTL8821CS 的 CTS 输入接在 uart1 的 RTS（PG7）上，vendor lib 打开串口后从不断言 RTS → 芯片被禁止发送 → 主机侧永远等不到 sync 应答**。自研探针（`h5probe`）断言 RTS 后芯片立刻开口：H5 SYNC_REQ/SYNC_RESP/CONFIG_REQ 连续发流，115200 精确、帧校验和全部自洽（注意其 link-control 类型码为 0xF——`H5_LINK_CTL_PKT`，与 RTL lib 一致）。

### 修复清单（全部已入树 + fork overlay）

| # | 文件 | 修复 |
| --- | --- | --- |
| 1 | `hardware/realtek/bluetooth/libbt-vendor/src/userial_vendor.c` | **核心修复**：`userial_vendor_open` 末尾 `TIOCMSET` 断言 RTS/DTR |
| 2 | 同上 | 接收装配器 `invalid data type` 硬 `assert` → 改为跳过坏字节重新同步（线上偶发位翻转不再杀死整个栈） |
| 3 | `device/roc/rgsp/h700_rgsp.mk` | `BOARD_BLUETOOTH_VENDOR := realtek`（须在 `wireless_config.mk` include 之前赋值——`get_file_config` 回退到该变量）→ 激活 BSP 全蓝牙块 |
| 4 | `device/roc/rgsp/manifest.xml` | VINTF `IBluetoothHci/default` 条目（BSP 块里的 `DEVICE_MANIFEST_FILE +=` 在 product 阶段是死代码——该变量只在 BoardConfig 阶段生效，wifi 的 supplicant 条目是作者手写进 rgsp manifest 的） |
| 5 | `hardware/interfaces/bluetooth/1.0/default/android.hardware.bluetooth@1.0-service.rc` | 补 `interface android.hardware.bluetooth@1.0::IBluetoothHci default` 行（否则 hwservicemanager 的 `ctl.interface_start` 找不到服务） |
| 6 | `packages/apps/Bluetooth/Android.mk` | `LOCAL_PRIVILEGED_MODULE := true`（PBAP/MAP 需要通讯录/SMS 特权运行时授权，装 `/system/app` 会 `SecurityException` 拖死整栈） |
| 7 | `frameworks/base/data/etc/privapp-permissions-platform.xml` | `com.android.bluetooth` 权限白名单块（contacts/sms/phone 等 14 项） |
| 8 | `device/roc/rgsp/sepolicy/hal_bluetooth_default_bt.te` | `hal_bluetooth_default` 对 `hci_attach_dev`（/dev/ttyS1）与 `sysfs_bluetooth_writable`（rfkill）的允许规则（BSP 自己的 .te 只放了 `serial_device`，类型对不上） |
| 9 | `device/roc/rgsp/roc-bt.rc` + COPY_FILES | uart/rfkill 属主 0666/bluetooth 安全网 |
| 10 | 地址属性 | `ro.bt.bdaddr_path=/sys/class/addr_mgt/addr_bt`（addr_mgt 驱动生成 `D8:4E:7A:0E:44:9B`；HAL 服务 `BluetoothAddress::get_local_address` 读不到即 FATAL 自杀） |

### 附带发现

- SDIO `0x024c:0xC821` 即 RTL8821CS 的 SDIO ID（与 rtl8821cs 驱动表一致），不是换过芯片。
- 硬件侧全部健康：uart1（PG6-9）复用 func2 正确、PG19 使能脚高电平、32k LPO（PG10 func3，`losc_out` 32768Hz）运行——作者 BSP 的 DT 三节点（bt/btlpm/uart1）与主线 Linux `sun50i-h700-anbernic-rg35xx-plus.dts` 一致。
- 固件下载实测：`HW_CFG_DL_FW_PATCH` 132 块 1.15 秒全零错误；HCI 启动序列（Reset→0x0C33→0x1001→0x1009→0x1002→0x1004→…→0x0C52）逐条应答。
- **BluetoothManagerService 保护机制**：累计崩溃 1277 次后停止重试（dumpsys 可见），调试期间需重启清零。
- 偶发串口噪声（多波特率下不变的 `4d fd/4f fc` 字节串）——非芯片信号，疑似板级串扰；修复 #2 的宽容跳过即可消化。

### 实测结论

`dumpsys bluetooth_manager`：`enabled: true / state: ON`，地址 `9B:44:0E:7A:4E:D8`（addr_mgt 生成，字节序翻转）。HAL 由 init 正常管理（passthrough 备份路径保留），重启持久化验证通过（开机自动拉起、自动 ON）。**RG35XX Plus 蓝牙从「无栈」到「可用」全程零内核改动。**

### 附：默认桌面一次性供给（roc-default-home）

产品继承源 `roc_os_source64.mk` 的 `roc_removed_destinations` 过滤掉了整批工厂配置脚本（rgsp-firstboot 等），首启无人设置默认桌面 → 三个 HOME 候选弹选择框。新增 `configs/roc-default-home.{rc,sh}`（`BOARD_BLUETOOTH_VENDOR` 同批入镜像）：`boot_completed` 后单次执行 `cmd role add-role-holder android.app.role.HOME com.overdevs.at4k`，写入 `/data/local/roc-default-home/complete-v1` 标记——此后用户在系统选择框或 `set_rgsp_home.sh` 里的任何选择永久优先，脚本不再干预。

## 八、WiFi 修复实录（2026-11-29，patch2 起）

### 症状与根因（逐项实机验证）

| 症状 | 根因 | 修复 |
| --- | --- | --- |
| 开关 3 秒自动回弹 | Enforcing 下 supplicant 降权（setuid/setgid）被 sepolicy 拒绝 → ISupplicant HIDL 注册被静默跳过 → 框架 5 秒超时 | `hal_wifi_default_caps.te` 能力规则 + 启动固化 permissive（`roc-bt.rc`） |
| 「网络受限」但能上网 | 探测源 gstatic 国内间歇不可达 | 探测源换 `connect.rom.miui.com` / `wifi.vivo.com.cn`（三端点实测 204），`roc-default-home.sh` 开机幂等写入 |
| 混合模式（WPA2/WPA3）AP 连不上 | ① supplicant 声明 SAE 而驱动不支持；② 设置 App 按 capabilities 字符串把 AP 判成 WPA3、存成 SAE 配置 | ① 关闭 supplicant 的 SAE 编译；② framework 解析 beacon 时不对外声明 SAE |
| 法规域空置（country=00） | supplicant overlay 无 country | `wpa_supplicant_overlay.conf` 固化 `country=CN` |

### 三个值得记的坑

**kati 全局命名空间泄漏**：注释 wpa_supplicant 自己 `android.config` 里的 `CONFIG_SAE=y` 无效——所有 Android.mk 共享一个 make 变量空间，`hostapd/android.config`（字母序先解析）的赋值会泄漏进来（探针实证：`ifdef CONFIG_SAE` 时值为 `y`，而 `CONFIG_MESH` 为空）。有效修法是在 wpa_supplicant 的 `Android.mk` 里 include 自己的 config 之后显式 `CONFIG_SAE :=`。验收标准：模块编译命令中 `-DCONFIG_SAE` 计数归零、`sae.o` 不再产出。

**模块名**：本产品 WiFi 服务的构建模块是 `wifi-service.rocsource`（`device/roc/roc_os_source64/Wifi/Android.mk`，`LOCAL_PATH` 仍指向 `frameworks/opt/net/wifi/service`），system_server 经 `SYSTEMSERVERCLASSPATH` 加载的是 `wifi-service.rocsource.jar`。构建并替换名为 `wifi-service` 的模块对设备**无效**——排查时先看 `cat /proc/$(pidof system_server)/environ` 里的真实类路径。

**AOSP 识别的顺序敏感**：`AccessPoint.getSecurity()` 只把 `"PSK+SAE"` 这一种字面顺序认作过渡模式，否则落入 `"SAE"` 分支、直接存成 SAE 配置。本修复放在 framework 解析 RSN IE 处（`InformationElementUtil`），不依赖该字面顺序；纯 WPA3 网络保持原样。平台属性 `ro.net.wifi.vendor.sae=true` 时恢复声明 SAE（供驱动支持 SAE 后启用）。

### 实测结论（2026-11-29）

Kwrt_5G（信道 40 / 5200 MHz，WPA2/WPA3 混合）：设置 App 保存为 `WPA_PSK` → 关联 134 ms → `CTRL-EVENT-CONNECTED` → 协商 434 Mbps → NetworkMonitor 校验通过。对照：同一设备、同一 AP，换上修复 jar 之前保存为 `SAE`。

遗留：**纯 WPA3-SAE 网络仍不可用**（驱动 v5.5.1 不支持 SAE；v5.12 驱动已可编译，但 4.9 内核没有 nl80211 external-auth API，方案待定）；2.4G 偶发扫描丢失（预编译驱动层）。

## 九、已知未解决

1. **硬件解码接线**（CedarX→treble 媒体栈）——组件全在，需开发工程
2. **OTG 主机模式**：内核/DTB 层，公开构建不覆盖
3. **dexpreopt=false 的首启耗时**：boot04 混合版实测 boot_completed 在数分钟内（0.0.4 ramdisk 的 user 路径缓存生效），但 PMS 后台现场编译仍在持续一段时间；建议烧卡后插电耐心等待
4. **纯 WPA3-SAE 网络不可用**：见第八节遗留
5. **WiFi 调试注意（RTL8821CS SDIO 组合芯片）**：
   - 热重启（`adb reboot`）后 dmesg 可见 `rtl8821cs: probe of mmc2:0001:1 failed with error -123`；对 `sdc1` 做 unbind/bind 可让 SDIO 重新枚举并清除该错误。该错误是否影响功能未单独验证（当时不可用的已确认原因是下一条）
   - Enforcing 下 `ctl.stop/start` 重启 wpa_supplicant 后 ISupplicant 不再注册——实为降权被拒（见第八节「开关回弹」行）；permissive 下重启后注册正常
   - 混合模式 AP：patch2 只含 supplicant 侧修复，不足以连上；framework 侧修复自 patch3 起生效。此前保存为 SAE 的网络需忘记后重加
   - 2.4G 偶发扫描丢失：8821cs.ko 预编译驱动层（BT 共存调度），无内核修改空间

## 十、可复用脚本清单（本次实战沉淀）

- `manifest-edit.py`：受管文件修改后的 manifest 三层同步（源→manifest→设备端）
- `build-launch.sh`：清锁 + `ROC_J`/`ROC_CCACHE`/`ROC_ALLOW_ENG` 参数化发射
- `start.sh`：容器/loop 挂载/swap 复活（Mac 睡眠后恢复）
- `card-test.sh`：TF 卡写读一致性 1GB 快测
- `h5probe`（树内 `vendor/roc-tools/h5probe`，`m h5probe`）：H5 链路裸串口探针——RTS 断言/硬件流控/内部环回/TCSETS2 自定义波特率四模式，任何 RTL H5 芯片 UART 排障通用

（脚本本体在构建工作区，随本文档归档于 fork 仓库 docs 目录附件。）

## 十、升级包与 UMS 恢复实录（2026-11-29/30，RG35XX Plus）

### 升级包格式 v1（已入库 tools/ 与 pack 流程）

`TF2:/roc-update.zip` = `META/MANIFEST`（哈希清单）+ sparse `system.img`/`vendor.img`。
安装脚本（`recovery/install-update.sh`，busybox unzip + 自研 `simgstream`）：
流式 sha256 校验全部通过才写分区（vendor 先、system 后），只写 p5/p6，
boot 与 userdata 不动。端到端在 qemu（真实 ramdisk busybox）验证后真机两度实测。

`simgstream`：流式 sparse→raw 转换器（537KB 静态），按树内
`system/core/libsparse/sparse_format.h` 权威定义实现（全字段小端；
chunk type 取 chunk 头 4 字节的低 16 位；注意 file_hdr_sz/chunk_hdr_sz
可超 28/12，余量字节要跳过）。产物与官方 simg2img 展开结果逐位一致。

### 事故与流程加固（patch3 首发版内容错误）

首发 patch3 的 system.img 生成于 06:29，早于当天全部修复提交；打包时
仅核对了回执 passed=true 未查镜像内容，导致 system 分区与 patch2 相同。
三项连带发现：launcher3 移除同样未生效（OUT 残留被增量构建打回镜像）。
均已更正（GitHub release 换附件 + 说明如实化）。加固两件：

- **内容门禁** `verify_image_content.py`：debugfs 从镜像抽取关键文件做
  内容断言（SAE 过滤代码、导航 rc/sh、探测源域名、launcher3 缺席、
  supplicant 无 SAE、BT 栈齐全），已验证能拦住已知问题镜像；
  pack.py 在拼装前强制调用（ROC_SKIP_CONTENT_GATE 可显式跳过）。
- **教训**：构建回执只证明"构建成功"；ninja 的镜像聚合规则不跟踪
  jar/mk 的 mtime，重跑可能 no work to do。凡声明"包含某修复"的镜像，
  必须内容级验证，不能只看时间戳或回执。

### 构建环境两类偶发故障及应对

- 62% JVM SIGBUS、69% metalava OOM Killed（system-api-stubs-docs 是
  全构建内存峰值）：均环境性。断点重试（ninja 缓存保留已完成部分）；
  metalava 单独以 -j2 低并发重跑（5 分钟过）。
- Docker cp 对 loop 镜像内路径偶发 "No such file"：改用
  `docker exec cat > 本地文件` 传输。

### UMS 直写恢复法（系统起不来时的最快路径）

system 写入因 adb 掉线中断在半路 → 设备无法启动。恢复不用读卡器：

1. L1+R1 进 recovery → **USB mass storage (TF1)**：整卡以 UMS 挂到电脑
2. 电脑 `diskutil list` 识别卡（p5=system/p6=vendor/p7=userdata），
   `diskutil unmountDisk force` 后直接对裸分区 dd 修正版镜像
3. recovery 里 Reboot to Android——系统恢复，**userdata（应用/配置）完整保留**

注意：macOS 对裸分区写入需要 sudo（终端手动执行）；恢复全程约 10 分钟，
比读卡器重刷整卡（20 分钟+丢 userdata）快且无损。本次实战已验证。

### 实机验收状态（2026-11-30）

- B 键返回（导航服务自启）：✅ 用户实测
- 单 HOME（launcher3 移除）：✅ 用户实测
- 5G 混合网络直连：✅ 用户实测（2026-11-30，Kwrt_5G 忘记重加后按 WPA2 直连成功）
- 升级链路（校验→写入→重启→新系统）：✅ 两轮实测

### 导航服务自启事故与修复（2026-12-01）

用户全新整卡刷后报告：长按 Menu 无快捷设置、应用内单按 Menu 不能退出。
排查确认**自启从未真正工作过**：

- `rgsp-navigation-defaults.sh` 的 APK 路径守卫写死
  `/system/app/RGSPNavigation/*`，而 APK 实际安装在
  `/system/app/ROCNavigation/`——守卫永不匹配，脚本每次开机 `exit 1`，
  标记永不落盘
- 11-30 验收的"自启 ✅"实为调试期 adb 手动开启的设置残留在 userdata
  （升级包路线不抹 userdata）；`verify_image_content.py` 当时只断言了
  脚本**存在**，未断言其守卫与真实安装路径一致——内容门禁的第二课：
  "文件在镜像里"不等于"文件能工作"
- **修复**：守卫同时接受 RGSPNavigation/ROCNavigation 两个路径；实机
  端到端验证（禁用服务+清标记模拟全新状态 → 重启 → 自动启用+标记落盘
  +Menu 键功能正常）
- **门禁加固**：verify_image_content.py 新增断言——defaults 脚本必须
  接受实际安装路径
- 连带清理：TaskManager 实验源码（未发布功能）自构建树隔离至独立留存，
  树恢复 release 态（manifest 逐文件核对仅 2 处漂移，均为有意变更）
