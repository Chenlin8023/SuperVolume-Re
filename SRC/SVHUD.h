// SVHUD.h — HUD 主类（SpringBoard 进程单例，复原自 decompiled/SuperVolume.arm64.c）
// 类注册于 __objc_classlist（5 类之一）；UIWindow=SVHUDOverlay，旧表格=SVHUDPanel

#import <UIKit/UIKit.h>

@interface SVHUDDownPan : UIPanGestureRecognizer
@property (nonatomic, assign) BOOL sv_requested;
@end

@interface SVAppSwipeAction : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
@end

@interface SVHorizontalStrip : UIScrollView
@end

@interface SVVolumeSlider : UISlider
@end

@interface SVHUD : UITableViewController <UIGestureRecognizerDelegate>
{
    NSMutableArray *_entries;          // 白名单快照 [{bundle,name,level,mix}]
    NSMutableArray *_runningEntries;   // 运行中子集（含 connected）
    NSMutableDictionary *_tokens;      // Darwin notify token 缓存（channel→NSNumber）
    NSMutableDictionary *_levels;      // bundle→NSNumber(level) 会话级内存值
    UIWindow *_window;                 // SVHUDOverlay
    UIWindow *_previousWindow;
    NSTimer *_timer;                   // 自动关闭计时器（唯一消失途径）
    BOOL _enabled;
    NSTimer *_launcherTimer;           // 1s refreshLauncher
    float _lastMediaVolume;
    BOOL _hasMediaVolume;
    NSTimer *_volumeTimer;             // 0.1s refreshVolumeDisplay
    NSUInteger _openCount;
}

@property (nonatomic, readonly) UIWindow *window;               // @0x10790
@property (nonatomic, readonly, getter=isEnabled) BOOL enabled; // @0x108c0

- (void)refreshLauncher;
- (void)publish:(NSString *)channel level:(float)level mix:(BOOL)mix active:(BOOL)active;
- (void)publishAll;
- (void)reloadSettings;
- (void)backgroundResetDefault:(NSString *)bundle;   // app 进后台回落默认增益（block 23）
- (void)resetTimer;
- (void)syncRunningEntries;
- (void)show;
- (void)renderCapsules;
- (void)refreshVolumeDisplay;
- (void)updateCapsule:(UIView *)capsule;
- (void)muteCapsule:(UIGestureRecognizer *)gr;
- (void)tapCapsule:(UITapGestureRecognizer *)gr;
- (void)dragCapsule:(UIPanGestureRecognizer *)gr;
- (void)hide;
- (void)begin:(id)sender;   // 遗留表格 UI（SVHUDPanel）
- (void)slide:(id)sender;
- (void)end:(id)sender;

@end

// 全局（SpringBoard 进程）
extern SVHUD *_SVController;
extern UIWindow *_SVGestureHUDWindow;
#ifdef __cplusplus
extern "C" {
#endif
// 调试期自证：白名单条目数（SVDiag.h，排障收尾后移除）
NSUInteger _SVHUDSavedCount(void);
float _SVMediaVolume(void);
// UIWindow sendEvent: 挂钩转入的窗口事件观察（纯观察：仅双指下滑呼出质心判定；
// 点空白关闭走 HUD 背景板，不经此路径）
void _SVObserveWindowEvent(UIWindow *wnd, UIEvent *event);
// 双指下滑手势安装（SpringBoard 与 app 共用；@0x64d0/@0x11c98/@0x18dc8）
void _SVInstallAppSwipe(UIWindow *win);
void _SVStartSwipeObservation(void);
void _SVRefreshAppSwipes(void);
// 横屏判定与横屏手势开关（SVGesture.m）
BOOL _SVWindowLandscape(UIWindow *window);
BOOL _SVGestureLandscapeEnabled(void);
// 双指下滑呼出总开关（SVGesture.m 实现；桌面质心路径与应用识别器路径共用，re.5）
BOOL _SVGestureSummonEnabled(void);
// 调试期：pid → 白名单 bundle（应用侧日志中继用；排障收尾后移除）
NSString *_SVBundleForPID(pid_t pid);
#ifdef __cplusplus
}
#endif
