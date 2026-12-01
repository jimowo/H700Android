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
| `build-support/public/overlay/device/roc/rgsp/sepolicy/media_codec_cedar.te` | 允许读 cedarc.conf |

manifest 纪律：以上 3 个 overlay 文件需经 `tools/public_build/manifest_tool.py set`
逐项入库（唯一合法写入口）；内容门禁 `verify_image_content.py` 应新增
「media_codecs.xml 含 OMX.allwinner.video.decoder.avc」+「ueventd 含 cedar_dev」断言；
之后走 `release.sh --doctor` → 全量管线。

## 7. HEVC/VP9 扩展波次结论（12-01，**未通过，不纳入正式 xml**）

在设备上按 cupid 模板加入 `OMX.allwinner.video.decoder.hevc/vp9` 声明并重建
MediaCodecList 后：

- 两条目在 MediaCodecList 的 ALL_CODECS dump 里**完全不存在**（连
  `types=[NONE]` 残骸都没有）——对应 `OmxStore::listRoles` 的
  `nodes.count(name)` 跳过：组件虽在 libOmxCore.so 的字符串表里，但运行时
  `IOmx.listNodes()` 没有注册它们；
- 参数化探针直接 `createByCodecName`（绕过列表）：两者均返回
  `Failed to initialize ..., error 0xfffffffe`，随后软解
  `c2.android.hevc.decoder` / `c2.android.vp9.decoder` 正常出帧
  （121 帧 / 68.3 / 64.2 fps）——**软解回退路径健康**；
- 组件名顺序调换、rank 属性、cedar_dev 权限均排除（avc 在同样条件下通过）；
- 插件层正常：`libawh265.so`、`libawh265soft.so`、`libawvp9HwAL.so` 加载与
  `register Vp9Hw decoder success` 均有日志，缺口在 **OMX wrapper 注册层**，
  与此前「CedarX 直连可用、MediaCodec 未注册 allwinner 组件」的记载吻合。

**判定：HEVC/VP9 不是配置能开的——需要 vendor prebuilt libOmxCore 的注册
修复（无源码，属新工程）；正式 overlay 只保留已验证的 avc 条目。**
若后续要强推：路径是替换/补建 libOmxCore 注册项或改走 Codec2 vendor 插件，
两者均需 vendor 侧工程，不属于本轮配置接线范围。

### 7.1 是芯片不支持吗？——不是（2026-12-01 CedarX 直连补证）

用户提问「是否 H700 芯片不支持」，追加取证结论：**芯片和驱动层支持 HEVC/VP9，
失败纯粹在 Android 媒体框架/vendor 预编译产物的接线层**。证据：

1. CedarX 插件层实测（demo 启动 logcat）：`libawh265.so`（HEVC 硬件解码器）
   与 `libawvp9HwAL.so` 均成功 dlopen，`register Vp9Hw decoder success` 正常
   输出——Allwinner CedarX 栈认识并装配了这两种格式的硬件解码器；
2. prebuilt 库存在明显 ABI 错位（同一日志）：
   `dlopen '/vendor/lib64/libawh265soft.so' fail: "... is 32-bit instead of 64-bit"`、
   `libawvp9soft.so` 同类报错。即 vendor 分区里标称 64 位的软解插件实际是
   32 位 ELF——这是 vendor 产物拼装问题，与芯片能力无关；
3. CedarX demo（`vdecoderDemo`）本身因已知 CFI 兼容病
   （`libMemAdapter.so(__cfi_check_fail)`，ROSETTA §5.5 记录过）无法在此二进制上
   直接验证 HEVC 出帧，但日志已足以定位「插件在、OMX wrapper 未注册」的分层事实；
4. 对照：H.264 在同一套库、同一 cedar_dev 权限下全链路通过（5 轮 63–65fps），
   证明 VPU 硬件、ION、显示链均健康。

**因果链最终表述**：H700 VPU 支持 HEVC/VP9 → vendor CedarX 插件可用 →
但 vendor 预编译的 `libOmxCore` 运行时未把这两个组件注册进 `IOmx.listNodes()`，
且部分插件 `.so` 32/64 位架构错放 → Android MediaCodec 框架层看不到它们 →
软解回退（健康）。修复需要 vendor 侧重编/重打包 `libOmxCore` 与错位插件，
或改走 Codec2 vendor 插件路线；非配置问题。

## 6. 已知限制与下一波次（历史记录的部分结论已被 §7 更新）

- 本轮只验 H.264 解码；HEVC/VP9/编码路径按 cupid 23 条声明清单逐波扩展。
- `libawmpeg4base.so` 插件初始化警告（Invalid plugin）不影响 avc 路径。
- 本机调试态（12-01 会话末已清理）：设备 vendor/etc/media_codecs.xml 已恢复
  release 版（sha256 `152e5797…`），VpuProbe 已卸载、`/data/local/tmp/vputest/`
  已删除；`/dev/cedar_dev` 的 0666 权限随重启恢复为 release 默认 0600，
  正式版由 ueventd overlay 在设备节点创建时落权。
- 软解回退保持可用：OMX.google.h264.decoder 与 c2.android.avc.decoder 未被禁用。
