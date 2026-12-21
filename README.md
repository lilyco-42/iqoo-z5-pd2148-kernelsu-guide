# vivo iQOO Z5 (PD2148 / V2148A) KernelSU 5.4 LKM + NeoZygisk + Vector (LSPosed) 完整实战指南

本仓库完整记录在 **Bootloader 锁定状态** 下的 **vivo iQOO Z5 (`PD2148` / `V2148A`, OriginOS 3 / Android 13, Linux `5.4.281-qgki`)** 上，从零打通以下整套链路的实测过程、踩坑排查、内核模块修复补丁与一键自动化脚本：

- **内核态 Root**：Android Clang 11.0.2 编译匹配 CFI / SCS 的 `kernelsu.ko`（KernelSU 3.3.2 / UAPI 7），通过运行时 LKM 加载并在 `Enforcing` 模式下稳定执行 `su`。
- **修复 5.4 内核 `su` 崩溃**：定位并修复 `sucompat.c` 将 `execve` 转换为 `execveat(O_PATH fd, "", AT_EMPTY_PATH)` 导致的 `HARD_RESET/PS_HOLD` 内核崩溃。
- **脱机手机端一键重获 Root**：通过本机 `127.0.0.1:5555` ADB + Termux + `Termux:Widget` / `Termux:Boot` / 桌面一键图标实现无电脑自恢复。
- **Zygisk + Xposed 全框架**：在 Late-Load LKM 模式下通过 `ksud soft-reboot` 成功拉起 **NeoZygisk v2.4 + Vector v2.2 (LSPosed)**，实测 `VectorZygiskBridge` 注入 `system_server` 成功。
- **OriginOS 3 全功能模块套件**：CorePatch 4.9、隐藏应用列表 HMA、雹 Hail、OriginOS 后台精简、`vivo主题增强`（匹配原版 `vivo主题 24.2.8.0` 30 项 Hook 实测全部生效）、CokoTools、GKD、TelemetryCleaner。

---

## 0. 成品工具包下载（夸克网盘）

懒得自己编译内核模块与逐个下载组件的同学，可直接下载已在本机实测通过的完整成品包（永久有效、无提取码）：

- **夸克网盘直链**：https://pan.quark.cn/s/fef27a1d845a
- **内含文件（共 15 项，均已去敏感信息）**：
  - `ghostlock54`（已内嵌修复版 `kernelsu.ko` 的加载器）
  - `kernelsu.11.stripped.ko`（Android Clang 11.0.2 编译 + `sucompat` 5.4 修复版）
  - `RerootOneTap.apk`、`reroot.sh`、`Reroot.sh`、`01-reroot.sh`（手机端脱机一键恢复）
  - `NeoZygisk-v2.4-289-release.zip`、`Vector-v2.2-3120-Release.zip`
  - `CorePatch-4.9.apk`、`Hail-v1.11.0.apk`、`HMA-V3.8.3.r520.9605640-release.apk`
  - `VivoRecentsClean-v1.0.2.apk`、`vivo-theme-helper-24.2.8.0-r1.apk`、`Theme_24.2.8.0_Original.apk`（SHA-256 `08783456...`）、`CokoTools-2.0.apk`

---

## 1. 目标设备与环境信息

| 项目 | 实测值 |
|---|---|
| 机型 / 代号 | vivo iQOO Z5 (`V2148A` / `PD2148`) |
| 系统版本 | OriginOS 3 (`ro.vivo.os.version=13.5`) / Android 13 (SDK 33) |
| 内核版本 | `5.4.281-qgki-g563683b5daaa` (`aarch64`) |
| 关键内核编译选项 | `CONFIG_CFI_CLANG=y`, `CONFIG_CFI_CLANG_SHADOW=y`, `# CONFIG_CFI_PERMISSIVE is not set`, `CONFIG_SHADOW_CALL_STACK=y`, `CONFIG_SECCOMP_FILTER=y` |
| Bootloader 状态 | Locked (`verifiedbootstate=green`)；实测直接写 `devinfo` 分区 `0x0d/0x0e` 不会通过 XBL `VerifiedBootDxe` 解锁校验，因此采用 **Late-Load LKM** 路线 |

---

## 2. 核心技术难点与关键修复

### 2.1 必须使用同代 Android Clang 11.0.2 编译 `kernelsu.ko`
目标内核开启了严格的 **`CONFIG_CFI_CLANG=y`（非 Permissive）** 与 **`CONFIG_SHADOW_CALL_STACK=y`**。
- 使用主机新版 Clang（如 Clang 22/23）编译出的 `.ko` 因 CFI Type ID / ABI 差异会在 `finit_module` 加载瞬间触发内核崩溃。
- 必须使用与设备内核同代的 **Android Clang 11.0.2 (`clang-r383902b`)** 搭配 `ld.lld` 与 ThinLTO 编译：

```bash
export PATH="/path/to/clang-r383902b/bin:$PATH"
make -C /path/to/kernel-5.4-tree \
  M=/path/to/kernelsu/src/kernel \
  src=/path/to/kernelsu/src/kernel \
  ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  CC=clang LD=ld.lld AR=llvm-ar NM=llvm-nm \
  OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump STRIP=llvm-strip \
  CONFIG_KSU=m KSU54_KSU_VERSION=32767 \
  -j$(nproc) modules
```

### 2.2 修复 `su` 执行即崩溃重启的根因（关键补丁）
模块成功加载且 KernelSU Manager 识别为「工作中 [越狱模式]」后，任意授权应用或 shell 执行 `su` 都会立刻触发 `HARD_RESET/PS_HOLD` 内核崩溃。

**排查过程**：
1. 对照 `vmlinux.elf` 反汇编核验 `task_struct`（`sighand=2192`, `seccomp.mode=2296`, `seccomp.filter=2304`, `cred=2120`）与 `struct cred`（`security=120`, `user=128`, `user_ns=136`, `group_info=144`, `non_rcu=152`）偏移全部一致。
2. 在 `sucompat.c` 与 `app_profile.c` 插入逐步 `pr_info` + `msleep` 埋点并实时采集 `/dev/kmsg`，确认：
   - `newfstatat`、`faccessat`、`fd_install`、`ksu_sulog_capture_sucompat` 与 `escape_with_root_profile()`（含 `setup_groups` / `setup_selinux` / `commit_creds` / `disable_seccomp` / `setup_mount_ns`）**100% 正常返回**。
   - 崩溃精确发生在 `ksu_handle_execve_sucompat_common()` 将 `execve` 改写为 `execveat(O_PATH fd, "", argv, envp, AT_EMPTY_PATH)` 并调用 `ksu_syscall_table_orig[__NR_execveat](regs)` 时。

**修复方案**：见 [patches/sucompat-5.4-execve-fix.patch](patches/sucompat-5.4-execve-fix.patch)。
在 `KSU_54` 分支中，先调用 `escape_with_root_profile()`，然后直接将 `*filename_user` 替换为 `ksud_user_path()` 并调用原始 `ksu_syscall_table_orig[orig_nr](regs)`，成功后调用 `ksu_install_su_fd()`。

**实测结果**：
```text
$ adb shell 'su -c "id; getenforce; /data/adb/ksud --version"'
uid=0(root) gid=0(root) groups=0(root) context=u:r:ksu:s0
Enforcing
ksud 3.3.2 (uapi: 7)
```

### 2.3 重新打包内嵌新版 `kernelsu.ko` 的加载器
注意加载器带 `-f` 参数时会把自身内嵌的 `kernelsu.ko` 覆盖写到 `/data/local/tmp/kernelsu.ko`。修改并重编 `kernelsu.ko` 后，必须重新 strip 并链接进加载器，否则 `-f` 会写回旧版未修复的模块：

```bash
llvm-strip --strip-debug -o kernelsu.11.stripped.ko kernelsu.ko
llvm-objcopy -I binary -O elf64-littleaarch64 -B aarch64 \
  --redefine-sym _binary_kernelsu_11_stripped_ko_start=_binary_kernelsu_ko_start \
  --redefine-sym _binary_kernelsu_11_stripped_ko_end=_binary_kernelsu_ko_end \
  --redefine-sym _binary_kernelsu_11_stripped_ko_size=_binary_kernelsu_ko_size \
  kernelsu.11.stripped.ko kernelsu_ko.o
aarch64-linux-android30-clang -O2 -pthread src/*.c kernelsu_ko.o -o ghostlock54
```

---

## 3. 手机端无电脑一键重获 Root（Termux + 本地 ADB）

由于 Bootloader 锁定，完整冷重启会清空内存中的 LKM，通过本机回环 ADB 实现手机端一键自恢复：

1. 开启持久化 TCP ADB（只需在电脑上配置一次）：
   - 设置 `persist.adb.tcp.port=5555`
   - 在 Termux 内安装 `android-tools`，生成并授权本地 ADB 密钥
   - 开启 Termux `allow-external-apps = true`
   - 将 Termux / Termux:Boot / Termux:Widget / KernelSU Manager / 一键启动器加入系统电池优化白名单：
     ```bash
     for pkg in com.termux com.termux.boot com.termux.widget me.weishu.kernelsu; do
       dumpsys deviceidle whitelist +$pkg
     done
     ```
2. 部署脚本（均已收录在 `scripts/` 目录）：
   - [scripts/reroot.sh](scripts/reroot.sh) → `~/reroot.sh`（带互斥锁、检测 `/sys/module/kernelsu` 防重复执行、加载后自动软重启拉起 NeoZygisk + Vector）
   - [scripts/Reroot.sh](scripts/Reroot.sh) → `~/.shortcuts/Reroot.sh`（Termux:Widget 桌面快捷方式）
   - [scripts/01-reroot.sh](scripts/01-reroot.sh) → `~/.termux/boot/01-reroot.sh`（Termux:Boot 开机自启）

---

## 4. Late-Load 模式下部署 NeoZygisk + Vector (LSPosed)

KernelSU 3.3.2 内置 `ksud soft-reboot`，可在**不卸载内核模块**的前提下重启用户态 `zygote64` 与 `system_server`，从而让 Zygisk 与 Xposed 框架在无解锁 BL 的设备上正常注入！

### 4.1 安装模块
```bash
adb shell 'su -c "/data/adb/ksud module install /data/local/tmp/NeoZygisk-v2.4-289-release.zip"'
adb shell 'su -c "/data/adb/ksud module install /data/local/tmp/Vector-v2.2-3120-Release.zip"'
adb shell 'su -c "pm install -r /data/adb/modules/zygisk_vector/manager.apk"'
```

### 4.2 关键坑点：二次软重启前必须清理旧守护进程
如果直接多次执行 `ksud soft-reboot`，旧的 `zygisk-ptrace64`、`zygiskd64`、`vectord` 会残留并占用 socket，导致新 `zygote64` 报错 `connecting to zygiskd failed with 2` 且 `VectorDaemon: No Vector module reached system_server`。

**正确软重启姿势**（已集成进 [scripts/reroot.sh](scripts/reroot.sh)）：
```bash
adb shell 'su -c "killall -9 zygisk-ptrace64 zygiskd64 vectord 2>/dev/null || true; sleep 1; nohup /data/adb/ksud soft-reboot >/dev/null 2>&1 &"'
```

重启完成后验证：
```bash
adb shell 'su -c "/data/adb/modules/zygisk_vector/cli status"'
# 预期输出：
# Framework Version: 2.2
# API Version: 102
# logcat 可见 VectorZygiskBridge: onTransact: action=GET_BINDER
```

---

## 5. OriginOS 3 (Android 13) 全功能模块搭配与避坑

> **避坑 1：不要装 LuckyTool**
> `com.luckyzyx.luckytool` 是 ColorOS/Oplus 专用模块，在 OriginOS 上拿到 Root 后会因缺少 `com.oplus.os.OplusBuild` 抛出 `NoClassDefFoundError` 直接闪退。

> **避坑 2：Android 13 的 CorePatch 选 `4.9`，不要选 `N-1.1`**
> `CorePatch N` 面向 Android 15+/16+，在 Android 13 上 Hook `PackageManagerService` 可能导致 `pm install` 卡死；请使用 **`CorePatch 4.9`**（包名 `com.coderstory.toolkit`）。

### 推荐已实测模块清单

| 模块 / 工具 | 版本 | Vector 作用域 | 功能 |
|---|---|---|---|
| **CorePatch** | `4.9` (`com.coderstory.toolkit`) | `system/0` | 核心破解：降级安装、跳过签名校验、允许覆盖不同签名安装 |
| **Hide My Applist (HMA)** | `v3.8.3` (`com.tsng.hidemyapplist`) | `system/0` | 对金融/检测类应用隐藏 Root 与 Xposed 应用列表 |
| **Hail（雹）** | `v1.11.0` (`com.aistra.hail`) | `system/0` | 应用冻结、隐藏、后台停用 |
| **OriginOS 后台精简** | `v1.0.2` (`io.github.x0wlx.vivorecentsclean`) | `com.bbk.launcher2/0` | 精简 OriginOS 最近任务界面 |
| **vivo 主题增强** | `24.2.8.0-r1` (`io.github.escosis.vivothemehelper`) | `com.bbk.theme/0` | 本地 `.itz`/`.ttf`/`mp4` 导入导出、去开屏与广告、客户端试用/会员判断增强 |
| **CokoTools** | `2.0` (`com.yorick.cokotools`) | Root 应用 | vivo / OriginOS 专用系统调优工具箱 |
| **GKD** | `v1.13.2` (`li.songe.gkd`) | 无障碍/Root | 开屏广告与弹窗自动跳过 |
| **TelemetryCleaner** | `v1.7` (`com.eynnzerr.telemetrycleaner`) | Shizuku / Root | 清理系统遥测与跟踪组件（需 Shizuku/Dhizuku 或 KernelSU Root 授权） |

### TelemetryCleaner 附件

仓库内已附用户提供的 `TelemetryCleaner v1.7` APK：[apks/TelemetryCleaner-v1.7.apk](apks/TelemetryCleaner-v1.7.apk)

- 包名：`com.eynnzerr.telemetrycleaner`，versionCode `10`，minSdk 28，targetSdk 37
- SHA-256：`04eefc57c6c13f1d6bcbe93d3d0b7ab0131dab7cdede052682cdc02448e3c287`
- 授权方式：安装后授予 Shizuku（`moe.shizuku.privileged.api`）或 KernelSU `su` Root 权限；首次运行按应用内提示连接即可。

```bash
adb install -r apks/TelemetryCleaner-v1.7.apk
# 已 root 的 KernelSU 环境可在管理器内把 Root 权限授予 com.eynnzerr.telemetrycleaner
```

### 关于 `vivo主题增强` 宿主要求（重要）
- OriginOS 3 出厂自带的 `com.bbk.theme` 版本为 `9.8.6.6`，而 `vivo主题增强 24.2.8.0-r1` 会精确校验宿主 **`24.2.8.0` (`100024280`)** 的 7 个 DEX 哈希（原版 APK SHA-256：`08783456dc1da09af021bc6bb14fcb90d8a499e13e6e56ddb59b40c10a65918f`）。
- 从 `Escosis/Modded-APKs` 的 `Theme_24.2.8.0` Release 下载原版官方签名 `Theme_24.2.8.0_Original.apk`，核对 SHA-256 一致后覆盖升级即可（不改动 `/system/app/BBKTheme`，随时可用 `pm uninstall-system-updates com.bbk.theme` 一键回滚到出厂 9.8.6.6）。
- 升级后重启 `com.bbk.theme`，在 `logcat` 搜索 `VivoTheme24` 可确认全部 30 项 Hook 注册成功。

---

## 6. 故障恢复说明（零变砖风险）

- 因为不修改 `boot` / `system` 分区，任何模块冲突或系统卡死，只需 **长按电源键 10–15 秒强制重启** 即可立即恢复 100% 干净的原厂系统。
- 若某个 KernelSU / Vector 模块导致软重启异常，可在 ADB 下用 `su -c "/data/adb/modules/zygisk_vector/cli modules disable <pkg>"` 或删除 `/data/adb/modules/<id>` 即可恢复。

---

## 7. 参考资料与致谢（上游开源项目）

| 项目 | 仓库地址 | 用途 |
|---|---|---|
| KernelSU | https://github.com/tiann/KernelSU | KernelSU v3.3.2 核心框架与 `ksud` |
| GhostLock | https://github.com/R0rt1z2/GhostLock | 运行时临时提权与 LKM 加载基础引擎 |
| iqoo-z6-temp-root | https://github.com/bxffhss/iqoo-z6-temp-root | 5.4 内核临时 Root 与模块构建参考 |
| NeoZygisk | https://github.com/JingMatrix/NeoZygisk | 面向 KernelSU 的 ptrace Zygisk 实现 |
| Vector (LSPosed) | https://github.com/JingMatrix/LSPosed | 现代 Xposed/LSPosed 框架与 `vector-cli` |
| CorePatch | https://github.com/LSPosed/CorePatch | Android 核心破解模块（Android 13 使用 4.9） |
| Hide My Applist | https://github.com/Dr-TSNG/Hide-My-Applist | 隐藏应用列表模块 |
| Hail（雹） | https://github.com/aistra0528/Hail | 应用冻结与后台管理 |
| vivo-theme-helper | https://github.com/Escosis/vivo-theme-helper | vivo 主题增强 Xposed 模块 |
| Modded-APKs | https://github.com/Escosis/Modded-APKs | 原版 `Theme_24.2.8.0_Original.apk` 归档与说明 |
| VivoRecentsClean | https://github.com/Xposed-Modules-Repo/io.github.x0wlx.vivorecentsclean | OriginOS 后台精简模块 |
| CokoTools | https://github.com/Yorick-Ryu/CokoTools | vivo / iQOO 实用工具箱 |
| GKD | https://github.com/gkd-kit/gkd | 规则化跳广告与界面自动化 |

---

## 8. 联系方式 / Contact

如有技术交流、适配反馈或问题讨论，欢迎联系：

- **QQ**：`1957374829`
- **QQ 群**：
  - Lilyco 开发交流群：`1007404002`
  - Lilyco 粉丝群 3：`1025622267`
  - Lilyco 卫戍协议群 2：`1105522922`
- **X (Twitter)**：[@lilyco42_42](https://x.com/lilyco42_42)
- **微信 (WeChat)**：`lilyco42`
- **Telegram**：[@Goth_DongHaitang](https://t.me/Goth_DongHaitang)
- **Discord**：[discord.gg/jkZSVqbCJ](https://discord.gg/jkZSVqbCJ)

---

> **免责声明**：本仓库仅记录个人自有设备上的 Android 内核模块调试、CFI 兼容与系统定制技术研究过程，除用户自行提供的 `TelemetryCleaner-v1.7.apk` 外，不含任何受版权保护的第三方闭源 APK 或私有密钥。请仅在个人自有设备与合法合规场景下测试使用。
