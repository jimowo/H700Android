# RG35XX Plus Recovery 移植实录（2026-11-29）

## 成果

RG35XX Plus 有了第一个实机可用的 recovery：**按住 L1+R1 开机进入**，菜单提供
TF1 整卡备份到 TF2、从 TF2 恢复、从 TF2 刷整卡镜像、USB 大容量存储（TF1 挂到
电脑）、重启到 Android / bootloader。正常开机零影响（无按键则原样启动 Android）。

基线与产物（社区构建者本机存档，哈希见目录内 `SHA256SUMS`）：

| 产物 | 说明 |
| --- | --- |
| `boot-recovery.img` | 刷入 boot 分区（mmcblk0p4）的引导镜像 |
| `backup/boot-stock.img` | 刷入前的原厂 boot 完整备份（回滚用） |
| `keycheck_plus.c` | Plus 专用组合键检测（只认 L1+R1 的内核真实码） |
| `repack.sh` / `verify.sh` | 基于 mkbootimg 的重打包与校验流程 |

## 来源与适配

**特别致谢 [gtr85566-coder](https://github.com/gtr85566-coder)**——本 recovery
完全建立在其 [rocosrg35xxhrecovery](https://github.com/gtr85566-coder/rocosrg35xxhrecovery)
项目之上：initramfs recovery 的整体设计（boot.img 内嵌、按键进 recovery、
LVGL 界面、备份/恢复/UMS 脚本族）与预编译的 recovery-ui/keycheck/reboot2
二进制均出自该项目，本仓库的移植工作（Plus 适配、按键修正、升级菜单、
误触修复）只是站在它的肩膀上做了增量。

（RG35XX-**H** 的 initramfs recovery）为参考。该仓库上传时文件名与内容大面积错位
（`main.c` 里是 shell、`lib.sh` 里是设备树），但其 `recovery-ramdisk.gz` 是完整成品：
191 个文件，含静态编译的 recovery-ui（LVGL 8.3）/ keycheck / reboot2 与全部脚本。

适配原则：**不替换对方 ramdisk，只取其 `recovery/` 目录（9 个文件）与 `init`
里的 8 行入口**，注入本机实机 boot 分区解出的 ramdisk（182 个文件）。对拍结果：
与本机原 ramdisk 逐文件一致，仅多 `recovery/` 与 init 差异。

## 两个必须记录的坑

**1. boot 基线不要用 pack.py 的中间文件。** `pack.py` 先用 0.0.1 模板拼装
`boot.raw`，之后 `ROC_USE_004_BOOT` 才把整卡前 212 MiB 替换成 0.0.4 官方引导链——
留在工作目录里的 `boot.raw` 是**替换前**的 0.0.1 模板（kernel/dtb/ramdisk 与实机
0.0.4 完全不同）。移植取基线的正确做法：直接读设备的 boot 分区（或解最终整卡镜像）。

**2. 按键判定必须以内核实拍为准。** `ANBERNIC-keys.kl` 写着 L1/R1=308/309
（BUTTON_L1/R1），但那是 Android 层的软映射；内核游戏手柄设备实际上报
L1=`BTN_WEST`(308)、R1=`BTN_Z`(309)（getevent 实拍多次确认）。最初按 .kl 编的
keycheck（认 TL/TR）实机无法进入。修正版只认 WEST+Z 后一次通过。同按两键的
上报完全正常（60 秒监听实拍，无硬件同按限制）。

## 打包与校验流程

1. `unpack_boot.py` 解设备 boot 分区：kernel 17,686,536 B / ramdisk 5,132,410 B /
   dtb 137,600 B，header v2（page 0x800，地址、cmdline 见 verify 输出）。
2. 注入：`recovery/` 目录 + init 在 `mkdir -p /dev/pts /dev/socket /android-root`
   之前插入 8 行入口（按键组合或 cmdline 含 `recovery` 即进 recovery）。
3. `fakeroot cpio -H newc | gzip -9` 重打 ramdisk（属主归 root），
   mkbootimg 按原参数重打包（脚本：`repack.sh`）。
4. 校验（`verify.sh`）：kernel/dtb 与设备原分区**逐字节一致**；ramdisk 往返
   解包与组装树逐文件一致；boot.img 24.0 MB / 分区 64 MB。
5. 刷入：`dd` 写 mmcblk0p4 后**整区回读逐字节比对**通过再重启。

## 已知限制

- `adb reboot recovery` 不可用（U-Boot 会寻找不存在的 recovery 分区卡 logo）——
  参考 README 已注明；进 recovery 只能开机按键或改 cmdline。
- recovery 界面为英文；对方 UI 源码（LVGL main.c）在残缺仓库中错位存于
  `backup.sh`，重编前需先确认其与 ramdisk 内二进制的对应关系。
- 后续计划：在 recovery 中增加「安装升级 zip」菜单（仅写 system/vendor），
  使版本升级不再需要整卡刷写；工具沉淀于 `tools/rg35xxplus-recovery/`。

## 菜单增项：二进制原地补丁法（2026-11-30）

recovery-ui 无源码（作者仓库文件错位，源码未随附），改菜单用 ELF 字符串
原地补丁，不重编：

- UI 按**固定路径**调用脚本（strings 可见 `/recovery/{backup,flash,restore,ums}.sh`），
  菜单标签同为二进制内字符串。
- 取 "Restore from TF2"（整卡恢复，语义最近）改造为升级入口：
  - 路径串 `/recovery/restore.sh`(20B) → `/recovery/update.sh`(17B) + \0 填充
  - 标签串 `Restore from TF2`(16B) → `Install update`(14B) + \0 填充
  - 新串均不长于原串，原地覆盖零风险；替换后断言新串在、旧串无
- `recovery/update.sh`：TF2 有 `roc-update.zip` 则走升级（MANIFEST 校验
  → simgstream 流式写 p6/p5），否则回落原整卡恢复逻辑；`lib.sh` 增
  `syspart N`（TF1 第 N 分区）辅助。
- 真机冒烟：补丁二进制运行正常（fb 报错属 Android 占用预期）；
  boot.img 刷入回读逐字节一致（sha256 `40c11f8e…`）。

**教训**：改第三方无源码工具的菜单，先 strings 摸清脚本调用方式与字符串
布局，能原地补丁就不重编——但产物必须留底（本目录 `recovery-ui-patched`），
且回退路径是重刷未补丁的 boot.img。

## ⚠️ 事故记录（2026-11-30）：recovery 注入导致启动时序故障

**现象**：设备在多次异常断电/热重启后，无法启动 Android，卡 ROC logo；
recovery 内报 "TF1 not found"；TF 卡拔插至读卡器数据完好（分区表、内容
全部正确）。

**切割验证**：刷回官方原版 boot 分区备份后设备立即正常启动——证明
本仓库注入的 ramdisk recovery 入口（init 第 18 行起的 keycheck 阻塞块）
在此启动时序下会阻塞 TF 控制器初始化。此前"正常开机零影响"的验证
未覆盖多次异常断电后的启动路径。

**影响范围**（2026-12-01 更正）：仅限**单独 dd 刷入设备的 recovery 实验
boot**（repack.sh 产物）。经逐字节核验，v0.0.4-patch3 **卡刷包的 boot 区
从未包含 recovery 注入**——boot 区 sha256 `67a2b4ec…`，其 ramdisk init 为
公开构建加固版（第 4 行即写明 "deliberately has no TF1 recovery path"，
无 /recovery、无 keycheck）。当时因设备变砖且无法即时排除，release 对
卡刷包一并挂了暂缓警示，属保守误伤。升级包路线（只写 system/vendor，
不碰 boot）自始不受影响。

**recovery 集成暂停，待重新设计**（已在 2026-12-01 按方案 1 落地，见下节）：
1. keycheck 移出主启动路径（TF 检测之后非阻塞检测），或
2. U-Boot 层判定按键后修改 cmdline（init 零注入），或
3. 独立 recovery 分区方案（需 GPT 改动）

原版 boot 备份（boot-stock.img）继续保留，供已刷用户恢复。

## ✅ 修复（2026-12-01）：注入点移至 TF1 检测之后，实机回归通过

**方案**：采用上节方案 1。注入锚点从 init 前部改到 TF1 检测完成之后
（`fail "TF1 is unavailable"` 判定行的下一行），keycheck 按键轮询只在
控制器探测成功后运行，不再可能阻塞 TF 初始化。注入脚本沉淀为
`tools/rg35xxplus-recovery/inject_init.py`（幂等，锚点不匹配即报错）。

**构建**：`ramdisk-fixed.gz`（6,429,980 B，含 /recovery 9 文件 + 注入版
init）→ repack → `boot-fixed.img`，sha256
`c239f4e63293a161605b77d468177101476bc567039546bb4bb7123eb9e0c554`。

**实机回归（RG35XX Plus，2026-12-01）**：

| 项 | 结果 |
| --- | --- |
| 刷入 boot 分区（p4）回读 | 逐字节一致（sha256 `c239f4e6…`） |
| 正常开机（adb reboot 热重启） | ~90 秒进 Android，`sys.boot_completed=1`，无卡 logo |
| L1+R1 冷启动 | 用户实测进入 recovery 菜单（Backup / Restore / Install update / UMS 等） |

**结论**：recovery 集成恢复。修复版 boot 已并入 v0.0.4-patch3 卡刷包
（boot 区原位替换，其余区域逐字节不变，双向哈希证明），升级包路线不变。
曾单独刷过实验 boot 的用户可改刷修复版 boot-fixed.img（随 release 提供）。
