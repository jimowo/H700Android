# ROC OS 升级包格式 v1

## 文件名与放置

升级包为 zip，放在 **TF2 卡根目录**，名字固定：

```
TF2:/roc-update.zip
```

（TF2 = 第二张 TF 卡。单卡机上外接读卡器里的卡即 TF2。）

## zip 内部结构

```
META/MANIFEST          # 必读：纯文本元数据（见下）
system.img             # Android sparse 镜像，展开 8 GiB（system 分区）
vendor.img             # Android sparse 镜像，展开 2 GiB（vendor 分区）
```

system.img 与 vendor.img 均为 **Android sparse 格式**（非压缩，zip 的 deflate
对 sparse 里的空洞重复压缩收益有限，且 recovery 端 busybox unzip 流式解压
内存占用更可控）。

## MANIFEST 格式（文本，每行一个键=值）

```
format=1
name=ROC OS v0.0.4-patch3
build_id=eng.root.20261128.134955
system_sparse_sha256=<sha256 of system.img inside zip>
vendor_sparse_sha256=<sha256 of vendor.img inside zip>
system_raw_bytes=8589934592
vendor_raw_bytes=2147483648
```

安装脚本逐键解析；任何必需键缺失或不匹配则拒绝安装。

## 安装流程（recovery 端 install-update.sh）

1. 定位 TF2、挂载、找到 `/roc-update.zip`
2. `unzip -p` 读 MANIFEST，校验 `format=1` 与必需键
3. **流式校验**：`unzip -p zip system.img | sha256sum` 与 MANIFEST 比对；
   vendor 同理。**校验不过即中止，不写任何分区**
4. `unzip -p zip system.img | simgstream | dd of=/dev/mmcblk0p5 bs=4M`
   （先写 vendor 后写 system；见下方顺序说明）
5. `sync` 后完成提示，卸载 TF2，等用户重启

## 分区表（RG35XX Plus，mmcblk0）

```
p1 special   p2 boot-resource   p3 env   p4 boot(64M)
p5 system(8G)   p6 vendor(2G)   p7 userdata
```

**升级只写 p5/p6，不碰 p4/boot 与 p7/userdata**——用户数据、已装应用、
WiFi 配置全部保留。引导链（p1-p4）与卡刷包完全同源，无漂移风险。

## 升级前提

设备 boot 分区须已刷入带 recovery 的引导镜像（本项目产物，见
docs/RG35XXPLUS_RECOVERY_20261129.md）。原厂 0.0.4 引导不含 recovery，
需先按该文档刷入或使用「整卡刷」升级。

## 与整卡刷的关系

- 整卡刷（card.img）：全量基线，含引导链；用于跨版本大升级/救援
- 升级包（roc-update.zip）：只换 system/vendor；日常版本迭代用
