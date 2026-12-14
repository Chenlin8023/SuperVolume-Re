# SESSION-HANDOFF — SuperVolume-Re 开发进度与资料交接

> 更新：2026-12-14。供归档与新会话接管用。完整坑清单在工作区记忆
> `memory/supervolume-0.1.15-re.md`；本文是它们的索引与现状快照。

## 1. 项目一句话

`com.xx.supervolume` 0.1.15（多路音频控制）的**完整逆向复原 + 交互增强**：
SpringBoard 单宿主 HUD（横排竖胶囊）+ 白名单应用进程音频引擎（每应用独立音量/混音）
+ root 守护进程动态改写注入名单 + 设置面板。仓库 **Chenlin8023/SuperVolume-Re**（public，MIT 由用户定）。

## 2. 当前状态（2026-12-14）

- 代码 head：`f85045b`（白名单页二期）+ 快照 `4d36b30`；CI 全绿。
- **现役包**：`artifacts/roothide-package/com.chenlin8023.supervolume.re_0.1.15-re.1_iphoneos-arm64e.deb`
  sha256 `45c275bf…`（终审 isa 10/10 + 4/4 全 auth、plain=0）。
- **未上源站**——发包/推 Release/合并产品仓库必须先问用户（长期授权只覆盖 CI 出包）。
- 设备：iPhone 15 Pro · iOS 17.2.1 · RootHide（jbroot `274E246E91791CD7`，会随引导重建变化）。
- 用户实机测到 sha `c0b86ba2`（音量修复轮）为止：**音量调节已生效**；`45c275bf`（白名单页）待装。

### 实机验证清单

| 功能 | 状态 |
|---|---|
| 面板开合/总开关/透明度滑条（实时）/自动关闭秒数 | ✅ 实机 |
| 音量键呼出（hardkey.inc/dec + SBVolumeControl + poll 三源） | ✅ 实机 |
| 点空白关闭（UIWindow sendEvent 挂钩内判定） | ✅ 实机 |
| 桌面双指下滑呼出（dy≥70 且 \|dx\|×1.25<dy） | ✅ 实机（_UISystemGestureWindow） |
| 守护进程按白名单重写注入名单 | ✅ 实机（filter updated bundles=6） |
| 抖音注入 + 引擎全活 + **音量调节生效** | ✅ 实机（PCM_CB b=1 / PCM_BIND b=1） |
| QQ阅读注入 + 音量生效 | ✅ 实机（PCM_CB b=17=互斥位生效） |
| 混音（session MixWithOthers 改写） | ✅ 用户确认 |
| **红果短剧（巨魔应用）/ 汽水音乐（越狱屏蔽）注入** | ❓ 待验：日志零 relay=未被注入，疑似装包后没彻底重启；重启后仍无 LOAD 才归因被挡 |
| 哔哩哔哩 | ❓ 未单独确认 |
| 白名单页 UI（f85045b 新增） | ❓ 待验 |

### 待办（优先序）

1. **用户装 `45c275bf` 复验**：白名单页 UI；红果/汽水**上滑彻底关闭再重开**→看「已连接」+调音量；
   回传 `/var/mobile/Library/SuperVolumeRe/diag.log`（看有没有 `relay LOAD [com.phoenix.video]`/`[com.soda.music]`）。
2. 若重启后仍无 LOAD → 巨魔/越狱屏蔽归因成立 → 按应用注入路线（TrollFools/JailFools，工作区有先例
   AppLock+/VolMan 2.1.4 形态）或接受限制（面板 footer 已注明「出现在列表不代表其音频引擎已获支持」）。
3. **发版前必做**：整文件移除 SVDiag 调试设施（清单见 §5）+ 版本 bump + 用户批准发包。
4. 止血开关：总开关关 = 守护进程把 filter 收回为仅 SpringBoard（偏离原版，GUI 级应急）。

## 3. 架构速记（协议真值）

- 通道：`com.xx.superVolume/app/<bundle>[/background|/running|/foreground|/defaults]`；
  全局：`/changed` `/open` `/hello` `/foregroundChanged` `/appearanceChanged` `/gestureChanged` `/appearanceState` `/gestureLandscapeState` `/debug/relay.<1..15>`。
- 增益 state = bit63 标记 | bit62 mix(接管位) | bit16 enabled | 低16位 gain×10000；**gain = level²**。
- 偏好域 `com.xx.superVolume`；键 `enabled` / `apps[{bundle,name,level,mix}]≤128` / `hudDismissSeconds`(1-120) / `hudBackgroundOpacity`(0-100) / `gestureLandscapeEnabled`。
- 守护进程 `SVInjectionSync`（root LaunchDaemon）：读 prefs → 校验（bundle 字符集/长度/排除 apelin+Preferences）→
  原子重写 `<jbroot>/usr/lib/TweakInject/SuperVolume.plist`（lstat root+普通文件校验，写后回读）。
- 音频三管线（互不重叠、各自独立缩放——**偏离原版的定案**）：AVPlayer/AVAudioPlayer `setVolume:`（base×gain）；
  AudioQueue `SetParameter`（64 槽表）；RemoteIO render callback/notify 逐样本缩放（`_SVClamp(gain)`）。
- PCM 槽位（0x50 字节/槽，`_Static_assert` 已加）：+0x18 formatType / +0x1C channels / +0x20 interleaved /
  +0x24 notifySkip（回调/notify 同 unit 互斥，防二次缩放）/ +0x25 bindSlot（格式读 Output scope）。

## 4. 偏离原版清单（都是有意为之，别"修"回去）

1. 改动 A/B/C：音量键呼出、点空白关、面板水平居中、HUD 材质可读性（SystemMaterial + tint ×0.35）、
   动态透明度滑条、待连接语义备注。
2. **三管线独立缩放**：拆掉原版「见过托管播放器/有队列就放弃 PCM」的启发式（抖音系必死）；
   render/notify gain 无条件 `_SVOutputGain()`；`_SVApply` 只受接管位控制。
3. **`_SVForcePCM`（汽水特例）整体移除**。
4. **总开关关 → daemon filter 收回为仅 SpringBoard**（止血开关）。
5. SpringBoard 双指：sendEvent 挂钩内质心判定为主（本机桌面双指只进 `_UISystemGestureWindow`，
   识别器永远只见单指——diag 实锤），原版识别器路线并存保留。
6. 面板「呼出音量 HUD」按钮：已按用户要求移除（2026-12-14）。
7. SVDiag/SVDiagRelay 调试设施（发版前移除，见 §5）。

## 5. SVDiag 移除清单（发版前逐项核对）

- 整文件删：`SRC/SVDiag.h`、`SRC/SVDiag.m`；Makefile 三个 `*_FILES` 里的 `SVDiag.m`。
- `Tweak.xm`：ctor 里的 SVDiagSetTag/SVDiagLog、`SVLogVolumeButtonSelectors`（3s 探测）、
  中继 handler（`SVDIAG_RELAY_NAME` 循环注册）、app 分支的 `SVDiagSetFileLogging(NO)`。
- `SVHUD.m`：`_SVBundleForPID`、`_SVHUDSavedCount`、`_SVObserveWindowEvent` 里的 SVDiagLog。
- `SVGesture.m` / `SVRootListController.m` / `SVApplicationList.m` / `SVInjectionSync.m`：SVDiagLog 调用与 import。
- 保留：音量键钩子本身（SVVolumeSummon 三源）、sendEvent 观察（改动 A 本体）。

## 6. 方法论与坑（浓缩版，详见记忆文件）

- **转写**：Ghidra 浮点参数前置显示——机器级参数序必须 llvm-objdump 核对；double 常量 `struct.unpack('<d')`
  小端读或看反汇编 `fmov/ldr` 立即数；cfstring 的 data 指针在 +16、length 在 +24，u16 长度按 code units×2。
- **hook 红线**：被 MSHookFunction 挂掉的 C 函数体内**直调函数名 = 无限递归**（只能走原函数指针）；
  `AudioQueueNewOutput` 真身 8 参（反编译只见 7）；`AudioOutputUnitStart` 钩子要返回 OSStatus；
  session `routeSharingPolicy` 是整数枚举不是 id。
- **PCM 格式判定**：交错流按 mChannelsPerFrame、**非交错流按 1**，字节判定用 mBytesPerFrame
  （交错立体声=8、非交错=4）——写反=全格式判死=音量全灭（实锤过）。
- **PS 框架**：override 判缓存读父类 ivar `_specifiers`（绝不能 self.specifiers）；set/get 必须传真
  `@selector(xxx:specifier:)`；`SVApplicationList : UITableViewController`（iOS 17 PSListController 无
  `initWithStyle:`）；父类判定看 superrefs/`llvm-nm -u` METACLASS 导入，别信 Ghidra 命名。
- **构建**：只走仓库 CI（Apple 工具链，AGENTS 规则 8）；push 前本地 `isa_check/syntax.sh`（WSL clang19
  `-fsyntax-only`，8 文件全绿）；出包后 `isa_check/_collect.sh` 跑终审。theos SDK 无
  `localizedCaseInsensitiveContains:`；`notify_register_dispatch` 块签名必须 `^(int)`。
- **调试**：设备无终端；SpringBoard 侧文件日志 `/var/mobile/Library/SuperVolumeRe/diag.log`（Filza 取回）；
  沙盒应用写不了共享目录 → `SVDiagSetFileLogging(NO)` + **SVDiagRelay 事件码**（每事件独立 notify 名
  `<relay>.<event>`，单槽会被相邻事件覆盖；实时音频线程一律不打点）；事件码表在 `SVDiag.h`。
- **基建**：本仓库 `.git/refs/heads/*` 发生过被清零/写坏（磁盘异常）——`git cat-file` 确认对象在，
  python 二进制写回完整 40 位 sha（文本模式会带 \r\n）；`wsl bash -c` 内联赋值会被吞 → 一律脚本文件；
  仓库工作区 CRLF，python 改写后要归一。
- 安装红线：包 id 是 `com.chenlin8023.supervolume.re`，装前必须卸原版 `com.xx.supervolume`（双重注入）。

## 7. 资料位置

- 反编译真值：`analysis/supervolume-0.1.15/decompiled/*.c`（dylib 500 函数 / prefs 202 / daemon 38，勿删）；
  总报告 `analysis/supervolume-0.1.15/REPORT.md`（注意其 §四旧数值有误，以代码注释为准）。
- 反汇编：`analysis/supervolume-0.1.15/tools/dis.sh`（WSL：`MSYS_NO_PATHCONV=1 wsl bash -c
  'bash .../dis.sh START STOP'`，KEEP=1 保留字面量行）；切片 `slices/*.arm64`。
- 字符串提取：python 解析 `__cfstring`（见记忆文件里的现成脚本）。
- 完整坑清单与轮次记录：工作区记忆 `supervolume-0.1.15-re.md`。
- 终审流程：CI 出包 → `isa_check/_collect.sh`（解包+拷贝+audit）→ 快照提交 `[skip ci]`。
