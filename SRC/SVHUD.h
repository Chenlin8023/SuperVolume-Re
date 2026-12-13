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
#ifdef __cplusplus
}
#endif
