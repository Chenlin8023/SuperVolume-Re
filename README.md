# SuperVolume-Re — superVolume 0.1.15 源码复原工程

逆向自 `com.xx.supervolume_0.1.15_iphoneos-arm64e.deb`（roothide 原生，MIT 未知，仅自用研究）。
真值来源：`analysis/supervolume-0.1.15/decompiled/*.c`（Ghidra headless 全量反编译，勿删）。
逐函数对照关系见 `analysis/supervolume-0.1.15/REPORT.md`。

## 状态

| 模块 | 文件 | 状态 |
|---|---|---|
| 常量/协议 | `SRC/SuperVolume.h` | ✅ 完整 |
| HUD 主类 | `SRC/SVHUD.h` / `SVHUD.m` | ✅ 核心全复原 + **改动 A（点空白关/居中）/B（材质/tint/字号）/C（待连接文案）** 已入码 |
| ctor/分派 | `SRC/Tweak.xm` | ✅ 完整 + **改动 A（音量键呼出）** 已入码 |
| 音频引擎 | `SRC/AudioHooks.h` / `AudioHooks.m` | ✅ 全族复原（AVPlayer/Renderer/AudioPlayer/Session/AudioQueue/RemoteIO PCM + 状态机 + 启动胶囊） |
| 面板主页 | `SRC/SVRootListController.h/.m` | ✅ specifiers/get/set 全复原 + 动态透明度滑条 + **改动 C 备注排版** |
| 白名单页 | `SRC/SVApplicationList.m` | ⚠️ 占位（方法表/语义定案，体 TODO） |
| daemon | `SRC/SVInjectionSync.c` | ✅ 完整复原（jbroot 反解/校验/原子替换/双域名回退） |
| 工程化 | Makefile / layout / control | ✅ 可打包（CI 产物需 isa 断言） |

**改动总览（用户拍板 2026-12-11）**：B=HUD 材质 SystemMaterial + tint ×0.35 + 字号提亮（动态滑条保留，实时生效）；A=音量键呼出（私有 AVSystemController 通知）+ 点空白关闭（胶囊过滤 delegate）+ 面板水平居中；C=仅面板备注（"待连接"=未注入/未重启，呼出方式说明同步更新）。

**协议兼容性**：notify 通道与偏好域保持 `com.xx.superVolume` 原名（最小 diff + 与原版偏好互通）；**包 id 与文件路径已改为 `com.chenlin8023.supervolume.re` / `SuperVolume.dylib` 同名同路径 —— 安装前必须先卸载原版 com.xx.supervolume**（同路径双装=双重注入）。

**待办（复原二期收尾）**：SVApplicationList 函数体 / legacy 表格 UI（begin/slide/end 行 cell）/ 面板头部卡片 _SVSettingsHeader / 后台探针 block 348 / foreground 通道写入块 / _SVPCMDiagnostics 体。真值全在 `analysis/supervolume-0.1.15/decompiled/`。

**构建红线**（AGENTS 硬规则 8）：含 ObjC 类+捕获块 → **必须仓库 CI（Apple 工具链）**，本地 clang19 仅语法自检；产物过 `isa: auth>0 plain=0` 断言；daemon 单独 entitlements（见 SVInjectionSync.c 头注）；`postinst/prerm` 已保 LF。

## 许可

**MIT**（见 [LICENSE](LICENSE)），Copyright (c) 2026 Chenlin8023。

- 本仓库为闭源插件 `com.xx.supervolume` 0.1.15 的**行为级净室复原**：全部源码重写，不含原包任何代码；
  协议真值取自其 arm64e 二进制的逆向分析，仅供学习研究与个人使用。
- 复原基准：原版协议通道与偏好域（`com.xx.superVolume`）保持原名以兼容原版偏好；
  包 id 已改为 `com.chenlin8023.supervolume.re`，安装前必须先卸载原版。
- 本仓库同时包含多项相对原版的原创增强（音量键三源呼出、点空白关闭、触摸层结构隔断、
  三管线独立缩放、白名单注入守护、诊断中继等），这部分为本仓库自有成果。
- 如你是原作者且认为本仓库内容侵犯权益，请提 issue，会及时处理。
