# VPU 接线 M0–W4 实测报告（2026-12-01）

> 配套 `docs/VPU_TREBLE_WIRING_PLAN_20261201.md`。本轮完成 W1（声明枚举）、
> W2（SELinux 清单收集）、W3（缓冲/显示链）、W4（选择策略）的**实机验证**，
> 五连稳定解码通过。正式 release 待 manifest 同步 + 全量构建 + 内容门禁。

## 1. 判决性结果

```
codec OMX.allwinner.video.decoder.avc types=[video/avc]   ← 能力查询通过
by-type avc decoder: OMX.allwinner.video.decoder.avc       ← 普通 App 默认路线
created decoder: OMX.allwinner.video.decoder.avc
output format 640x480
DONE frames=121 bytes=31893 fps=63.6 (OMX.allwinner.video.decoder.avc)
VERDICT: HARDWARE DECODE PATH WORKS
```

5 次连续运行 63.6/63.9/64.9/64.5/63.8 fps、121/121 帧、零 crash。
测试源：ffmpeg `testsrc` 640x480@24 H.264（120 帧）；探针
`~/Documents/35xx-plus/vpu-probe/VpuProbe/`（dump MediaCodecList + 编码名指定
解码到 Surface + 帧数/fps 报告），证据 `vpu-probe/evidence/`。

## 2. 完整因果链（本轮最大产出）

1. `media_codecs.xml` 加 `OMX.allwinner.video.decoder.avc` → 解析成功、
   IOmxStore 枚举到节点、by-name 能创建组件（creatByCodecName 成功）。
2. **关键机制**：MediaCodecList 构建时 `OmxInfoBuilder.queryCapabilities`
   会真实实例化每个 OMX 组件来探测能力。当时 `/dev/cedar_dev` 是
   `0600 root:root`，`mediacodec`(uid 1046) 打不开 → `VeInitialize` 报
   `open /dev/cedar_dev fail` → **失败清理路径 `VeRelease(NULL)` 崩溃
   media.codec 服务**（tombstone: VeRelease+20 ← OmxDecoderCreate+352 ←
   OMX_GetHandle）；能力被摘除 → `types=[NONE]` → by-type 永远跳过硬件。
3. `chmod 0666 /dev/cedar_dev` + 重启 omx 服务使列表重建 →
   `types=[video/avc]` → H.264 默认 `OMX.allwinner`，无 rank 花招。
   **正式修复用 0660 mediacodec:mediacodec（收紧，见 ueventd overlay）。**
4. ION/gralloc 链**没有问题**：出帧正常、5 轮无花屏/无崩溃——W3 预案 A
   （树内重编 non-CFI 库）大概率用不上。

## 3. 走过的弯路（结论，勿重复）

- `rank="1"` xml 属性、`debug.stagefright.omx_default_rank`、`debug.stagefright.ccodec`
  全部试过——**均非杠杆**：真正决定 by-type 的是 `types=[NONE]` vs
  `[video/avc]`，即 cedar_dev 权限下能力查询的成败。正式 xml 无需 rank。
- `update="true" enabled="false"` 试图禁用 c2.android.avc.decoder 在 vendor
  parser 里必然失败（`cannot update non-existing codec`）——C2 条目由 APEX
  parser 管理，vendor xml 看不见它。
- `adb shell screenrecord` 在这台 BSP 上只录 4 帧静态流；测试素材用 Mac
  ffmpeg 生成（`/tmp/probe-src.mp4`，120 帧）。
- scoped storage 挡 `/sdcard/probe.mp4` 读取；测试文件放 app 私有目录
  （`requestLegacyExternalStorage` 不足）。
- 探针自身两个 bug：`decoding` 标志没置 true（循环体从未跑）；
  `dumpCodecList` 的 by-type 试建无异常保护（ccodec=0 时炸 app）。
- 权限修复**必须在列表构建前生效**：运行期 chmod 后要重启
  `vendor.media.omx` + `media` 才会重建 MediaCodecList（重启设备亦可，
  但正式版由 ueventd 在设备节点创建时即设权，无此窗口）。

## 4. SELinux 清单（W2）

唯一拒绝：`mediacodec` 读 `/system/etc/cedarc.conf`（system_file:file），
2 条/次组件创建，非致命（无此文件解码照常）。已写
`device/roc/rgsp/sepolicy/media_codec_cedar.te` 放行。cedar_dev 访问零拒绝
（BSP 策略本就允许 mediacodec→cedar_device）。

## 5. 正式改动集（已放 overlay，待同步 manifest 与构建）

| 文件 | 作用 |
| --- | --- |
| `build-support/public/overlay/device/roc/rgsp/configs/media_codecs.xml` | 加 avc 硬件声明（原有 product COPY_FILES 规则已安装它） |
| `build-support/public/overlay/device/roc/rgsp/ueventd.rgsp.rc` | `/dev/cedar_dev 0660 mediacodec mediacodec` |
| ~~`media_codec_cedar.te`~~ | **已放弃**：treble 结构性死锁——/system 类型须挂 `system_file_type`（sepolicy_tests 属性检查），挂上又被 domain.te 的 vendor→system neverallow 拦（mediacodec 读不了）；donor BSP 把这套规则整文件注释正是此因。cedarc.conf 读取失败**非致命**（CedarX 回退默认配置，九次硬解验证均带此拒绝通过），保持与上游一致，avc 噪声见 §4 |

manifest 纪律：media_codecs.xml 与 ueventd.rgsp.rc 已经
`manifest_tool.py set` 同步（输入为 `android/h700-android10/` 基线树副本）；
内容门禁已加 6 条断言（3 条 xml 声明 + 3 条 .so ELF 64 位）；发布走
`release.sh`（ABI 补丁已接入 doctor/build 阶段）。注意 sepolicy 不再有任何改动。

## 7. HEVC/VP9 扩展波次（12-01：**最终已修复，三格式全通过**）

### 7.0 最终状态（vendor ABI 重打包后）

**H.264 / HEVC / VP9 三格式硬解全部通过**：三轮 × 三格式共 9 次解码，
均为 `VERDICT: HARDWARE DECODE PATH WORKS`、零崩溃：

```
video/avc  -> OMX.allwinner.video.decoder.avc   121帧 64.1-64.4 fps
video/hevc -> OMX.allwinner.video.decoder.hevc  121帧 63.7 fps
video/vp9  -> OMX.allwinner.video.decoder.vp9   121帧 61.7-62.3 fps
```

修复前两者 `enumerated=false` + `createByCodecName 0xfffffffe`；修复后
`enumerated=true` 且三条 by-name 直创全部成功——证明根因不是芯片、不是
OMX 注册缺失，而是下面 7.1 的 prebuilt ABI 错误。

### 7.1 根因：上游 `_64` 目录里的 32 位库（已实证）

扩展波次初期按 cupid 模板加入 HEVC/VP9 声明后：

- 两条目在 MediaCodecList 的 ALL_CODECS dump 里完全不存在，
  `createByCodecName` 返回 `0xfffffffe`；
- CedarX demo 日志揭示关键证据：
  `dlopen '/vendor/lib64/libawh265soft.so' fail: "... is 32-bit instead of 64-bit"`
  （`libawvp9soft.so`、`libawwmv12soft.so` 同类）；
- 树内审计：`frameworks/av/media/libcedarc/library/androidq_64/` 共 23 个
  `.so`，其中恰好这 3 个是 32 位 ELF（BuildID 与 `_32` 版本相同）；
  `amm60_64/` 中同名库是正确 64 位且依赖列表完全一致；
- 所以「OMX 节点未注册」的表象是 ABI 错位导致 CedarX 插件加载失败，
  进而组件能力探测失败的**下游症状**，不是独立根因。

### 7.2 修复（vendor 侧重打包，已实机验证）

1. 从 `library/amm60_64/` 取 3 个正确 64 位库，覆盖
   `library/androidq_64/` 中的错误文件（备份在 `/work/binary-fix-backup/`）；
2. 重编 vendor 变体：`m libawh265soft.vendor libawvp9soft.vendor
   libawwmv12soft.vendor -j8`；确认 `vendor/lib64/` 输出为 ELF 64-bit aarch64；
3. 固化到外置盘 `/Volumes/MORE/roc-build/binary-fixes/20261201-cedarx-abi/`
   （3 个 `.so` + 幂等 `apply.sh`；哈希：
   `a6c8a241…`/`197ddc26…`/`8bc0ad4d…`）——全量 prepare 后须先跑该脚本再构建；
4. 实机三格式三轮稳定通过（7.0）。

**注意**：CedarX demo 自身仍会崩 `__cfi_check_fail`（libMemAdapter CFI 与
demo 混编问题，ROSETTA §5.5 已记录），与 Android MediaCodec 路径无关，
不影响本修复结论。

### 7.3 正式 overlay 更新

`build-support/public/overlay/device/roc/rgsp/configs/media_codecs.xml` 需追加
HEVC 与 VP9 两条声明（已实机验证），连同 3 个二进制经外置盘固化，一并进入
下次发布管线；正式构建步骤：
`apply.sh` → manifest/prepare → `m libaw*.vendor` → `release.sh --doctor` → 全量。


## 6. 已知限制与下一波次（历史记录的部分结论已被 §7 更新）

- 本轮已验 H.264/HEVC/VP9 三格式解码（见 §7）；编码路径与其余长尾格式（mjpeg/mpeg4/vc1 等）未验证，按 cupid 声明清单逐波扩展。
- `libawmpeg4base.so` 插件初始化警告（Invalid plugin）不影响 avc 路径。
- 本机调试态（12-01 会话末已清理）：设备 vendor/etc/media_codecs.xml 已恢复
  release 版（sha256 `152e5797…`），VpuProbe 已卸载、`/data/local/tmp/vputest/`
  已删除；`/dev/cedar_dev` 的 0666 权限随重启恢复为 release 默认 0600，
  正式版由 ueventd overlay 在设备节点创建时落权。上述状态为 §7 修复前记录；
  §7 修复验证阶段曾临时恢复探针 xml/so/APK，最终发布前需再次按同一清单清理。
- 软解回退保持可用：OMX.google.h264.decoder 与 c2.android.avc.decoder 未被禁用。
