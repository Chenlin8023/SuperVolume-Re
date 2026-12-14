# SESSION-HANDOFF — SuperVolume-Re 开发进度与资料交接

> 更新：2026-12-14。供归档与新会话接管用。完整坑清单在工作区记忆
> `memory/supervolume-0.1.15-re.md`；本文是它们的索引与现状快照。

## 1. 项目一句话

`com.xx.supervolume` 0.1.15（多路音频控制）的**完整逆向复原 + 交互增强**：
SpringBoard 单宿主 HUD（横排竖胶囊）+ 白名单应用进程音频引擎（每应用独立音量/混音）
+ root 守护进程动态改写注入名单 + 设置面板。仓库 **Chenlin8023/SuperVolume-Re**（public，MIT 由用户定）。

## 2. 当前状态（2026-12-14）

- 代码 head：`391737a`（移除卡片装饰定版，0.1.16-re.8）+ 快照见 git log；CI 全绿。
- **冒烟候发包**：`artifacts/roothide-package/com.chenlin8023.supervolume.re_0.1.16-re.4_iphoneos-arm64e.deb`
  sha256 `55eccff1…`（5d62855：**背景板结构隔断**——HUD 窗口铺满场景+透明承接层点按关闭，
  回退 re.2/re.3 的 sendEvent 吞并与跨进程通道（应用侧通道实测不可靠且误伤胶囊点击），
  净 -69 行；终审全绿 isa 10/10 + 4/4 auth、plain=0）。
  **待实机冒烟**：抖音视频区点空白关 HUD 不暂停且胶囊仍可调音量 / Sileo 图标 / 语义日志 / 三源/双指/胶囊拖动。
- **冒烟候发包（定版候选）**：`artifacts/roothide-package/com.chenlin8023.supervolume.re_0.1.16-re.8_iphoneos-arm64e.deb`
  sha256 `222472d9…`（391737a，89,732 字节；终审全绿 isa 10/10 + 4/4 auth、plain=0）。
  re.8 = 视觉定版：**移除卡片装饰**，触摸层全屏 2% 隐形黑（点任意空白关闭），胶囊条屏幕中部居中、
  可视上限 7 个超出左滑；删「卡片背景」组与 hudBackdropOpacity（触摸浓度=常量）；保留「HUD 呼出」
  双开关（双指下滑 / 音量变化）。**用户实测通过后即推送仓库+上架越狱源**（发布需用户最终点头，
  README 需注明复现自 com.xx.supervolume 0.1.15、仅供学习研究）。
  源码规模：14 文件 ~3,656 行（复原层~60% / 原创增强~30% / 工程设施~10%）。
  re.7 = ①全屏关闭修复：SB 覆盖窗触摸仲裁只认非透明渲染区（re.6 全 clear 卡片外穿透实锤），
  触摸层改 2% 隐形黑全屏截断；②卡片改暖色玻璃（systemUltraThinMaterialDark + 暖琥珀衬色，
  浓度=hudBackdropOpacity）；③卡片定版：固定横卡左右留白 24pt、垂直居中、圆角 24、胶囊居中、
  可视上限 floor(345/46)=7 个超出左滑；④新开关 `volumeKeySummonEnabled`（音量变化呼出，默认开，
  关闭后音量键/控制中心只调音量不弹 HUD）；面板「双指下滑手势」组更名「HUD 呼出」并加开关行。
  re.6 经验：卡片化视觉可行，但触摸层必须非零透明度。
- 历史包：`0.1.16-re.6` sha `e3504f8e…`（卡片化视觉/暖棕实机看过）；`0.1.16-re.5` sha `e920bb36…`
  （背景板机制✅）；`0.1.16-re.2` sha `8d583c74…`（图标✅）；`0.1.15-re.1` sha `45c275bf…`（达标）。
  artifacts 留 0.1.15-re.1 基线 + re.4/5/6/7。
- 历史包：`0.1.16-re.4` sha `55eccff1…`（未上机）；`0.1.16-re.3` sha `8cf58034…`（跨进程吞并失败）；
  `0.1.16-re.2` sha `8d583c74…`（图标✅）；`0.1.15-re.1` sha `45c275bf…`（用户确认达标）。
- **未上源站**——发包/推 Release/合并产品仓库必须先问用户（长期授权只覆盖 CI 出包）。
- 设备：iPhone 15 Pro · iOS 17.2.1 · RootHide（jbroot `274E246E91791CD7`，会随引导重建变化）。
- **`45c275bf` 已实机验证（2026-12-14 diag.log 回传）：用户确认达到要求**。装包后 SpringBoard
  （pid 20751）稳定运行 16h 无重启；白名单页已实际使用。判读见下表后「日志判读」。

### 实机验证清单

| 功能 | 状态 |
|---|---|
| 面板开合/总开关/透明度滑条（实时）/自动关闭秒数 | ✅ 实机 |
| 音量键呼出（hardkey.inc/dec + SBVolumeControl + poll 三源） | ✅ 实机 |
| 点空白关闭（UIWindow sendEvent 挂钩内判定） | ✅ 实机（吞并版待复验，re.2 起） |
| 插件图标（bundle PNG×3 + control `Icon:` 字段，re.2 起） | ❓ 待验：Sileo 列表 + Settings 列表 |
| 桌面双指下滑呼出（dy≥70 且 \|dx\|×1.25<dy） | ✅ 实机（_UISystemGestureWindow） |
| 守护进程按白名单重写注入名单 | ✅ 实机（filter updated bundles=6） |
| 抖音注入 + 引擎全活 + **音量调节生效** | ✅ 实机（PCM_CB b=1 / PCM_BIND b=1） |
| QQ阅读注入 + 音量生效 | ✅ 实机（PCM_CB b=17=互斥位生效） |
| 混音（session MixWithOthers 改写） | ✅ 用户确认 |
| **红果短剧（巨魔应用）/ 汽水音乐（越狱屏蔽）注入** | **定案（2026-12-14）：不追求注入**——此类应用只需混音效果，已由注入侧应用的 MixWithOthers 改写达成（用户确认）；footer 备注已覆盖 |
| 哔哩哔哩 | ❓ 可选（不在当前白名单，未测） |
| 白名单页 UI（f85045b 新增） | ✅ 实机（07:05 panel open；savedApps=2 落盘：抖音+QQ阅读） |

### 日志判读（diag.log 2026-12-14，1948 行，03:36→19:41）

- **抖音**：3 次 LOAD（03:36/14:23/16:52，a=0xffff=16 个 ObjC 钩子全装 + C 钩子/令牌位 0x0f91）；
  STATE a=0xf（valid|takeover|mix|enabled）gain=1.0；SESSION/POLICY mix 位=1（options 0x6D 含 MixWithOthers）；
  PCM_CB slot0 fmt=1 / PCM_BIND slot1 fmt=1，05:41、14:24、19:32 多会话全活；REPAIR b=0 全程无错误码。
- **QQ阅读**：在白名单但本轮未测（前轮 c0b86ba2 已验 b=17 互斥位；45c275bf 引擎侧仅移除汽水 ForcePCM 死代码，可选复验）。
- **红果/汽水**：日志零事件=从未被注入，巨魔/越狱屏蔽归因成立——按定案不再追注入路线。
- HUD/手势：三源呼出（hardkey/SBVolumeControl/poll）、点空白关、双指阈值判定（dy=56.7<70 正确丢弃；
  锁屏 dy=84 被 protected-data 正确拦截）、show skipped（锁屏）均符合设计。
- 日志 ~90% 是 SVDiag 调试噪音（pan/gesture-install/probe 173+ 行），随发版移除消失。

### 待办（优先序）

1. **发版改造 `0.1.16-re.1`**（方案已出，待用户批准执行）：SVDiag **瘦身而非整删**——保留文件日志与
   中继骨架供最终用户自助分析，删触摸流/probe/TICK 等调试打点（§5 已按 2026-12-14 用户决策修订）；
   面板加日志地址说明（`/var/mobile/Library/SuperVolumeRe/diag.log`）；control bump →
   语法自检 → push CI → `_collect.sh` 终审 → 快照 `[skip ci]`。
2. **实机冒烟**（re.2 包）：语义日志落盘；面板底部「诊断日志」说明；**抖音点空白关 HUD 不再同时暂停视频**；
   Sileo 列表出现图标；HUD 三源呼出/双指/胶囊拖动；Settings → 开发者列表图标。
   QQ阅读已通过使用检验（2026-12-14），不再单独复验；白名单页无功能调整（RE 阶段收尾）。
3. **发包**：用户批准后推 Release/上源站（未获批准前不动）。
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

1. 改动 A/B/C：音量键呼出、点空白关（**背景板版**（re.4 起，对齐 VolMan 架构）：HUD 窗口铺满场景、
   全透明背景板承接胶囊外所有触摸，点背景板关闭；触摸被窗口系统结构隔断、绝不落到底层界面。
   历史教训：sendEvent 吞并（re.2）在应用进程拦不到透传；跨进程通道（re.3）应用侧不可靠且胶囊误关——均已回退。
   SB 侧 sendEvent 钩子保留仅作桌面双指质心判定）、面板水平居中、
   HUD 材质可读性（SystemMaterial + tint ×0.35）、动态透明度滑条、待连接语义备注。
2. **三管线独立缩放**：拆掉原版「见过托管播放器/有队列就放弃 PCM」的启发式（抖音系必死）；
   render/notify gain 无条件 `_SVOutputGain()`；`_SVApply` 只受接管位控制。
3. **`_SVForcePCM`（汽水特例）整体移除**。
4. **总开关关 → daemon filter 收回为仅 SpringBoard**（止血开关）。
5. SpringBoard 双指：sendEvent 挂钩内质心判定为主（本机桌面双指只进 `_UISystemGestureWindow`，
   识别器永远只见单指——diag 实锤），原版识别器路线并存保留。
6. 面板「呼出音量 HUD」按钮：已按用户要求移除（2026-12-14）。
7. SVDiag/SVDiagRelay 调试设施（发版前按 §5 修订版瘦身：保留日志与中继，只删调试打点）。
8. **巨魔/越狱屏蔽应用不追求注入**（2026-12-14 用户定案）：红果短剧、汽水音乐类应用只需混音效果，
   由注入侧应用的 session MixWithOthers 改写满足（其后台播放不被注入应用打断）；
   不引入 TrollFools/JailFools 按应用注入路线。

## 5. SVDiag 改造清单（2026-12-14 修订：瘦身保留，不再整文件移除）

> 用户决策：**保留日志记录能力**（文件日志 + 中继）供最终用户自助分析，并在面板注明日志存放地址。
> 原「整文件删 SVDiag.h/.m + Makefile 条目」作废；SVDiag.h/.m 及三个 `*_FILES` 条目全部保留。

**删（调试噪音，占日志 ~90%）**：

- `Tweak.xm:67-81,184`：`SVLogVolumeButtonSelectors` + 3s dispatch_after（启动 probe）。
- `SVGesture.m:76,83,89`：pan touchesBegan/Ended/Cancelled 打点——每次触摸 dispatch_sync 落盘，
  既是洪流（日 1100+ 行）也是 SpringBoard 性能负担；**识别器方法本体保留**（双指呼出逻辑在方法里）。
- `SVGesture.m:126,131`：swipe began/ended 原始轨迹；保留 `:137 swipe dropped`（protected-data 拦截）
  与 `:150 swipe accepted` 语义行。
- `SVHUD.m:283`：two-finger ended 原始轨迹（sendEvent 观察本体与 `:314 blank tap` 保留）。
- `SVHUD.m:200`：`swipe gesture installed window=` 改为每窗口类只记一次（现每次建窗都打，日 173 行）。
- `AudioHooks.m:1094-1099`：TICK/TICK2 事件；其周期定时器若仅服务打点则连定时器一并删
  （省周期唤醒，执行时核实无其他职责）。`SVDiag.h` enum 与 `SVDiag.m:123` names 表同步删两位。

**留（语义日志，最终用户可自助判读）**：

- 文件日志骨架 `SVDiagLog/SVDiagWrite`（候选目录回退 + 256KB 超限重来机制不变）与中继
  `SVDiagRelay/SVDiagRelayLog`（沙盒 app 侧唯一日志通道——「没注入 vs 注入了没接上」靠它区分，
  红果/汽水归因即实证）。节流「同一事件前 6 次必发、之后每 64 次一次」不变；实时音频线程禁打点红线不变。
- 中继事件：LOAD/STATE/SESSION/POLICY/PCM_CB/PCM_BIND/PLAYER/QUEUE/REPAIR/LIFECYCLE/STARTUP。
- SpringBoard/守护进程/面板现有语义行全部保留：ctor 版本行、summon source、show ok/skipped、
  notify open/changed、volume poll change、`SVInjectionSync.m` 全部（filter updated/unsafe/master off/
  bootstrap/prefs 异常——「静默失败必须留日志」原则的主要载体）、panel open、prefs set readback、
  whitelist saved/visible、reloadSettings。
- 音量键钩子本体（SVVolumeSummon 三源）与 sendEvent 观察（改动 A 本体）不动。

**新增**：

- `SVRootListController.m`：主面板底部新增「诊断日志」说明组——路径
  `/var/mobile/Library/SuperVolumeRe/diag.log`（应用侧经中继汇入同一文件），Filza 可取回，反馈问题时附上。
- `layout/DEBIAN/control`：Version bump `0.1.16-re.1`。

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
