# VPU 系统级硬解接线拆解方案（2026-12-01）

> HANDOFF §4 待办「VPU 系统级硬解接线」。目标：让普通 App 经 MediaCodec
> API 拿到 Allwinner VPU 硬解（H.264 起步），软解保留兜底。
> 本文全部基于实测基线（活设备 = 12-01 release 卡）与树内证据，非推测。

## 0. 实测基线（全部已核，2026-12-01）

| 层 | 实况 | 证据 |
| --- | --- | --- |
| 应用选择 | 一律软解 `c2.android.avc.decoder` | ROSETTA §5 播放实测 |
| 声明入口 | `/vendor/etc/media_codecs.xml` = **纯软解**，注释「Software codecs only; RGSP hardware video codecs are not qualified」，0 硬件条目 | 活设备 grep -c = 0 |
| vendor OMX 库 | **全在设备上**：`libOmxCore/libOmxVdec/libOmxVenc/libVE/libMemAdapter` | 活设备 /vendor/lib64 |
| HAL 注册 | `IOmx/default`、`IOmxStore/default` 注册成功（从未被框架真正调用到解码） | ROSETTA §5 |
| 硬件层 | VPU 624MHz、`/dev/cedar_dev`(150,0, cedar_device:s0)、ION、CedarX 库链全健康；xplayerdemo 直连硬解 45 分钟零崩溃 | ROSETTA §5.5、§5.8 |
| donor xml | `device/softwinner/cupid-common/configs/media_codecs.xml`：**23 条 OMX.allwinner 声明**（avc/hevc/mjpeg/mpeg1-4/h263/vp6/8/9/vc1/wmv/divx/xvid/avs + 编码 avc/mjpeg） | 树内 |
| SELinux | rgsp sepolicy **零 cedar 规则**（目录里只有蓝牙/WiFi 三个 .te）；donor 自带的 `vendor/aw/homlet/sepolicy/mediacodec.te` **整文件被注释**——上游从未让这套栈过 SELinux | 树内 |
| VINTF | rgsp manifest.xml **无任何 media 条目**（IOxm 注册路径待核） | 树内 grep 空 |
| 已知 donor 病 | `h700-media-compat.rc` 首行：「The donor AwMetadataRetriever dereferences its failed legacy ION allocator」——donor 媒体栈对 legacy ION 有解引用类缺陷，Vdec 路径同类风险需实测 | 树内 |
| 环境 | 本 ROM 启动为 **permissive**（patch2 起 roc-bt.rc 固化）——SElinux 拒绝只记录不拦截，**有利于 bring-up 期收集规则，但正式版仍应补规则** | ROSETTA §8 |
| CFI | vendor CFI-on 的 libvdecoder/libMemAdapter 与自编链混用时曾 `__cfi_check_fail`；树内重编 non-CFI 版已验证可行 | ROSETTA §5.5 |
| 缓冲区 | gralloc 为 `gralloc.rocsource`（产品列表）；libOmxVdec 经 libMemAdapter(ION) 出帧——**ION↔gralloc 句柄兼容性是最大未知项** | roc_os_source64.mk |

**结论：这是「从未接线」而非「不可用」。** 库、驱动、HAL 全在且健康；
缺的是声明→SELinux→缓冲区链→选择策略四段从未被人走过。

## 1. 目标与非目标

- **目标（本方案）**：H.264 解码走 `OMX.allwinner.video.decoder.avc`
  （MediaCodec surface 模式）；软解自动兜底；30 分钟稳定；实机 App 可感知
  （视频播放不再靠 CPU 软解满载）。
- **非目标**：Codec2 vendor 插件（全新开发，OMX 路线不通才考虑）；
  secure decode；编码路径；HEVC 及长尾格式（后续波次）。

## 2. 拆解：五段独立可验证的接线（每段有判据、可单独回滚）

### W1 声明与枚举（半天，纯配置）
1. `device/roc/rgsp/configs/media_codecs.xml`：在 google include 之外**只加
   一条** `OMX.allwinner.video.decoder.avc`（从 cupid xml 抠出 avc 段，
   rank 低于软解可后调）。先一条的原因：暴露面最小，故障定位不掺格式变量。
2. 判据（探针，活设备即可跑）：
   - `logcat -s OMXMaster OmxInfoBuilder MediaCodec ACodec` 起播时出现
     `OMX.allwinner.video.decoder.avc` 枚举/实例化日志
     （本机 `dumpsys media.player` 为空 dump，不能用作探针）
   - 若枚举不出：查 libOmxCore 组件表（它自带注册表，xml 只是暴露层），
     `strings /vendor/lib64/libOmxCore.so | grep allwinner` 核对组件名拼写
3. VINTF：核对 IOmx/IOmxStore 的注册方式；若走 manifest 强校验则补条目
   （先例：蓝牙条目是手写进 rgsp manifest.xml 才生效的，BSP 块的
   `DEVICE_MANIFEST_FILE +=` 在 product 阶段是死代码——ROSETTA §7 #4）

### W2 SELinux 规则（半天，permissive 收集 → codify）
1. 本 ROM permissive：起播后 `logcat -b events | grep avc` 收集
   media.codec 域对 cedar_device/ion/sunxi_soc_info 等的真实拒绝清单
2. 据实写 `device/roc/rgsp/sepolicy/media_codec_cedar.te`（参照 donor 的
   `homlet/mediacodec.te` 注释清单，只放实际命中的规则）
3. 判据：拒绝清单归零；顺带验证 enforcing 下（临时 `setenforce 1`）解码不受阻

### W3 缓冲区/显示链（1–2 天，最大未知，含已知风险预案）
1. 测试路径：MediaCodec decode-to-Surface（先自建微型测试 apk 或用任一
   播放器 + logcat 判定），**不经过会干扰判定的 UI 复杂度**
2. 预期故障模式与预案：
   - ION 解引用崩溃（donor 病同类）→ **预案 A**：树内重编
     libOmxVdec/libMemAdapter（源码在树，non-CFI 版已在 §5.5 验证可编）
   - CFI 检查失败 → 同预案 A（树内重编）
   - gralloc 句柄不匹配（花屏/绿屏/黑屏）→ 查 libOmxVdec 的 buffer 模式
     开关（多数 Allwinner Vdec 有 copy/native-window 双模式），选 copy
     模式先跑通再优化
3. 判据：720p/1080p H.264 出图正确、`dumpsys gfxinfo`/logcat 确认
   OMX.allwinner 实例化、CPU 占用显著低于软解对照

### W4 选择策略与真实场景（1 天）
1. rank 调整让 H.264 首选硬件、软解为 fallback（`media_codecs.xml` 序
   与 rank；必要时 `media_codecs_performance.xml` 性能数字）
2. 真实场景：IPTV（http/udp 组播——CedarX TLS 限制的规避已有先例）、
   本地 mp4、AT4K 内视频
3. **回滚判据**：去掉 xml 条目/组件初始化失败时，播放自动落回
   c2.android.avc.decoder 不坏——这是发布安全线
4. 判据：真实 App 播放日志显示走 OMX.allwinner；软解 fallback 路径实测可用

### W5 稳定性阶梯（1 天）
- 30 分钟连续播（IPTV + 本地各一轮）；待机/唤醒；后台/前台切换
- 热重启后 cedar_dev 复位情况（结合已知 SDIO 热重启坑记录）
- 之后按波次扩格式：HEVC → mjpeg → cupid 清单其余（每波独立验证独立发布）

### W6 收口（半天）
- 内容门禁新增断言：media_codecs.xml 含 avc 硬件条目、sepolicy 文件在
  （`tools/public_build/verify_image_content.py`——两次事故的教训，
  「构建成功 ≠ 修复在镜像里」）
- 走完整 release 管线出正式资产（`release.sh --doctor` 先行）

## 3. 工程落点清单（预计全部改动集）

| 文件 | 动作 |
| --- | --- |
| `device/roc/rgsp/configs/media_codecs.xml` | 加 avc 硬件条目（W1）|
| `device/roc/rgsp/sepolicy/media_codec_cedar.te` | 新建（W2）|
| `device/roc/rgsp/manifest.xml` | 视 IOxm 注册方式补 VINTF 条目（W1）|
| `device/roc/rgsp/h700_rgsp.mk` | 若新增 xml（performance）则补 COPY_FILES |
| `tools/public_build/verify_image_content.py` | 新增断言（W6）|
| （预案 A 时）`vendor/aw` 或 device overlay 重编 libOmxVdec/libMemAdapter | 仅当 W3 触发 |

迭代节奏：诊断期用 eng 变体 `adb root/remount` 直推 xml/so 快速循环
（SETUP-dev §四已有先例）；正式产物只走 release 管线。

## 4. 风险登记

| 风险 | 概率 | 对策 |
| --- | --- | --- |
| ION/gralloc 句柄不兼容（donor 病） | 中 | 预案 A 树内重编；copy 模式降级 |
| CFI 冲突 | 中 | 预案 A（已验证可行路径） |
| 枚举不出（组件名/注册表对不上） | 低 | libOmxCore strings 核对，必要时树内查 core 注册表 |
| 624MHz VPU 实际档位低于预期（1080p 掉帧） | 低 | xplayerdemo 已证 H264 硬解稳定；surface 合成开销需实测 |
| 破坏软解回退 | 低 | W4 回滚判据为发布门禁 |
| UART 抓 panic 需求 | 中 | 若 W3 硬崩且 logcat 不可读，按 ROSETTA 建议上 UART |

## 5. 工期与里程碑

M0 探针+最小声明可用（W1+W2，~1 天）→ M1 测试链路出图（W3，1–2 天）
→ M2 真实 App 走硬解+回退安全（W4，1 天）→ M3 稳定性+门禁+正式包（W5+W6，1.5 天）。
**H.264 硬解总计 3–5 个工作日**，与 HANDOFF「预估周级」一致。
HEVC/长尾格式、编码路径为后续波次，单独排期。

## 6. 素材索引

- 直连参考实现（CedarX 裸 API）：`/Volumes/MORE/roc-build/sync-out/`
  （vdecoderDemo.c、xplayerdemo、deinterlace_null.c + bp 文件）
- donor 声明：`device/softwinner/cupid-common/configs/media_codecs.xml`（23 条）
- donor sepolicy 注释清单（规则 checklist 源）：`vendor/aw/homlet/sepolicy/mediacodec.te`
- 分层健康证明与全部实测：`docs/ROSETTA_BUILD_20261125.md` §5/§5.5/§5.8
- 验证平台：12-01 release 卡（本机 adb root 可用，permissive）
