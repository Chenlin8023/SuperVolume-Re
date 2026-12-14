// SuperVolume.h — 全局常量与跨进程协议（复原自 dylib __cstring/__ustring/__cfstring）
// 对应 decompiled/SuperVolume.arm64.c 中的 cf_* 常量

#import <Foundation/Foundation.h>
#import <notify.h>
#import <os/log.h>

#define SV_DOMAIN           @"com.xx.superVolume"        // CFPreferences 域（HUD/dylib 侧，AnyHost）
#define SV_DOMAIN_DAEMON    @"com.xx.supervolume"        // 守护进程读取域（全小写，双域名设计）

// 通知名
#define SV_NOTIF_CHANGED            @"com.xx.superVolume/changed"
#define SV_NOTIF_OPEN               @"com.xx.superVolume/open"
#define SV_NOTIF_GESTURE_CHANGED    @"com.xx.superVolume/gestureChanged"
#define SV_NOTIF_APPEARANCE_CHANGED @"com.xx.superVolume/appearanceChanged"
#define SV_NOTIF_HELLO              @"com.xx.superVolume/hello"
#define SV_NOTIF_FOREGROUND_CHANGED @"com.xx.superVolume/foregroundChanged"
#define SV_NOTIF_DEBUG_SWEEP        @"com.xx.superVolume/debug/sweep"
#define SV_NOTIF_GESTURE_LANDSCAPE_STATE @"com.xx.superVolume/gestureLandscapeState"
#define SV_NOTIF_APPEARANCE_STATE   @"com.xx.superVolume/appearanceState"

// 每 app 通道：SVChannel(bundle) + 后缀
#define SV_CHANNEL_FMT   @"com.xx.superVolume/app/%@"
#define SV_CHANNEL_BG    @"/background"   // HUD→app：增益 state（见下方位域）
#define SV_CHANNEL_RUN   @"/running"      // app→HUD：pid（connected 信标）
#define SV_CHANNEL_FG    @"/foreground"   // app→HUD：前台时刻（µs）
#define SV_CHANNEL_DEF   @"/defaults"     // app→HUD：请求重发保存的 level

// 偏好键
#define SV_KEY_ENABLED       @"enabled"
#define SV_KEY_APPS          @"apps"                 // [{bundle,name,level,mix}]，≤128，bundle≤179
#define SV_KEY_HUD_SECONDS   @"hudDismissSeconds"    // 1–120，默认 5，inf→5
#define SV_KEY_HUD_OPACITY   @"hudBackgroundOpacity" // 0–100（%），默认 70
#define SV_KEY_LANDSCAPE     @"gestureLandscapeEnabled"
#define SV_KEY_BACKDROP_OPACITY @"hudBackdropOpacity"  // 0–100（%），默认 40，背景板遮罩不透明度
#define SV_KEY_GESTURE_SUMMON   @"gestureSummonEnabled" // 双指下滑呼出开关，默认开
#define SV_KEY_VOLUME_SUMMON    @"volumeKeySummonEnabled" // 音量变化呼出开关（音量键/轮询），默认开

// 增益 state 位域（notify_set_state 64 位）
//   bit63 = 有效标记；bit62 = mix；bit16 = active；低 16 位 = gain*10000
#define SV_STATE_MARKER 0x8000000000000000ULL
#define SV_STATE_MIX    0x4000000000000000ULL
#define SV_STATE_ACTIVE 0x10000ULL
#define SV_STATE_GAIN_SCALE 10000.0

// UI tag
#define SV_TAG_TINT     0x38e  // 910 胶囊填充层
#define SV_TAG_PERCENT  0x38f  // 911 %数字
#define SV_TAG_STATUS   0x390  // 912 系统音量"系…"

// HUD 文案（__ustring，UTF-16）
#define SV_STR_CLOSE        @"关闭"
#define SV_STR_TITLE        @"音量混音器"
#define SV_STR_CLOSE_TITLE  @"关闭混音器"
#define SV_STR_EMPTY        @"暂无运行中的应用\n打开已勾选的应用后即可调节"
#define SV_STR_INDEPENDENT  @"独立音量"
#define SV_STR_WAIT_CTRL    @"等待控制连接"
#define SV_STR_FOOTER1      @"双击静音，点击高度设音量，也可上下拖动"
#define SV_STR_FOOTER2      @"双击设为静音，点击或拖动保存音量，应用加载插件后生效"
#define SV_STR_PENDING      @"待连接"
#define SV_STR_SYS_FMT      @"系%.0f"
#define SV_STR_SYS_NA       @"系—"
#define SV_STR_A11Y_FMT     @"HUD刻度 %.0f%%，系统音量 %.0f%%"
#define SV_STR_A11Y_NA      @"HUD刻度 %.0f%%，系统音量暂不可用"
#define SV_STR_SYS_MEDIA    @"系统媒体音量 %.0f%%"

// UI 常量（renderCapsules / show / _SVShowStartupHUD）
#define SV_CAPSULE_W        38.0
#define SV_CAPSULE_H        150.0
#define SV_CAPSULE_STRIDE   46.0
#define SV_CAPSULE_RADIUS   19.0
#define SV_PANEL_H          180.0
#define SV_PANEL_MIN_Y      60.0
#define SV_WINDOW_INSET_X   8.0
#define SV_TINT_R 0.12f   // 原版反汇编立即数：0x3fbeb851eb851eb8 / 0x3fe51eb851eb851f / 0x3fe3851eb851eb85
#define SV_TINT_G 0.66f   // （此前按反编译文本误读成 0.49/0.658/0.622，已更正）
#define SV_TINT_B 0.61f
#define SV_TINT_FACTOR_ORIG 0.18f  // 原版衬底浓度（逆向真值）
#define SV_TINT_FACTOR      0.35f  // 【改动 B】提浓改善可读性

// 手势
#define SV_SWIPE_NAME        @"SVTwoFingerDownSwipe"
#define SV_SWIPE_MIN_DY      70.0
#define SV_SWIPE_DX_RATIO    1.25   // dy > |dx|*1.25
#define SV_SWIPE_THROTTLE    0.5

// 时间
#define SV_VOLUME_TIMER_INTERVAL 0.1   // refreshVolumeDisplay 轮询
#define SV_LAUNCHER_TIMER_INTERVAL 1.0 // refreshLauncher 轮询
#define SV_BINDING_TIMER_INTERVAL 2.0  // app 侧重绑 timer（2s）

// 白名单硬上限
#define SV_APPS_MAX 128
#define SV_BUNDLE_MAX_LEN 179
