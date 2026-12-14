// SVHUD.m — 核心方法完整复原（对照 decompiled/SuperVolume.arm64.c，锚点见每方法头注释）
// 构建红线：Apple 工具链/CI（含 ObjC 类+捕获块），本地 clang19 只做语法自检。

#import "SuperVolume.h"
#import "SVHUD.h"
#import "SVDiag.h"
#import <notify.h>
#import <os/log.h>
#import <dlfcn.h>
#import <sys/sysctl.h>
#import <objc/message.h>

SVHUD *_SVController = nil;
UIWindow *_SVGestureHUDWindow = nil;
static NSHashTable *_SVPlayers;      // app 进程侧弱引用表（本文件仅声明，实现在 Tweak.xm）

#pragma mark - C helpers（全部已复原）

// @0x8430
id _SVRead(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key,
        (__bridge CFStringRef)SV_DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
}

// @0xdf24 — clamp[0,1]，inf→1
float _SVClamp(float v) {
    if (isinf(v)) return 1.0f;
    return MIN(1.0f, MAX(0.0f, v));
}

// @0x6e4c — 感知平方曲线
float _SVGainForLevel(float level) {
    float v = _SVClamp(level);
    return v * v;
}

// @0x6dd4 — "com.xx.superVolume/app/<bundle>"
NSString *_SVChannel(NSString *bundle) {
    return [NSString stringWithFormat:SV_CHANNEL_FMT, bundle];
}

// @0xc7e0 — hudBackgroundOpacity 0-100→0-1，默认 70，inf→0.7
float _SVHUDBackgroundOpacity(void) {
    id v = _SVRead(SV_KEY_HUD_OPACITY);
    double d = 70.0;
    if ([v respondsToSelector:@selector(doubleValue)]) d = [v doubleValue];
    if (isinf(d)) return 0.7f;
    double clamped = MAX(0.0, d);
    clamped = MIN(100.0, clamped);
    return (float)(clamped / 100.0);
}

// @0x8a30 — hudDismissSeconds 1–120，默认 5，inf→5
double _SVHUDDismissSeconds(void) {
    id v = _SVRead(SV_KEY_HUD_SECONDS);
    double d = 5.0;
    if ([v respondsToSelector:@selector(doubleValue)]) d = [v doubleValue];
    if (isinf(d)) return 5.0;
    return MIN(120.0, MAX(1.0, d));
}

// @0xd564 — AVSystemController 私有取系统媒体音量；失败 NAN
float _SVMediaVolume(void) {
    Class cls = NSClassFromString(@"AVSystemController");
    SEL sharedSel = NSSelectorFromString(@"sharedAVSystemController");
    SEL getSel = NSSelectorFromString(@"getVolume:forCategory:");
    if (!cls || ![cls respondsToSelector:sharedSel]) return NAN;
    typedef id (*Send0)(id, SEL);
    typedef BOOL (*Send2)(id, SEL, float *, NSString *);
    id shared = ((Send0)objc_msgSend)(cls, sharedSel);
    float vol = NAN;
    if ([shared respondsToSelector:getSel]) {
        BOOL ok = ((Send2)objc_msgSend)(shared, getSel, &vol, @"Audio/Video");
        if (!ok || isinf(vol)) return NAN;
        return _SVClamp(vol);
    }
    return NAN;
}

// @0xc9d8 — 应用图标三级兜底
UIImage *_SVAppIcon(NSString *bundle) {
    SEL iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:iconSel]) {
        UIImage *img = ((id(*)(id, SEL, NSString *, id, CGFloat))objc_msgSend)
            ([UIImage class], iconSel, bundle, @0, [UIScreen mainScreen].scale);
        if (img) return img;
    }
    SEL proxySel = NSSelectorFromString(@"applicationProxyForIdentifier:");
    Class LSProxy = NSClassFromString(@"LSApplicationProxy");
    id proxy = nil;
    if (LSProxy && [LSProxy respondsToSelector:proxySel])
        proxy = ((id(*)(id, SEL, NSString *))objc_msgSend)(LSProxy, proxySel, bundle);
    SEL variantSel = NSSelectorFromString(@"iconDataForVariant:");
    if (proxy && [proxy respondsToSelector:variantSel]) {
        NSData *data = ((id(*)(id, SEL, NSInteger))objc_msgSend)(proxy, variantSel, 2);
        if (data.length > 0) {
            UIImage *img = [UIImage imageWithData:data];
            if (img) return img;
        }
    }
    return [UIImage systemImageNamed:@"app.fill"];
}

// @0x9a00 — pid 路径→NSBundle→bundleIdentifier 比对（proc_pidpath）
static int (*_SVProcPidPath)(int, char *, uint32_t);
static BOOL _SVProcessMatchesBundleInitOnce;
BOOL _SVProcessMatchesBundle(pid_t pid, NSString *bundle) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        _SVProcPidPath = (int (*)(int, char *, uint32_t))dlsym(RTLD_DEFAULT, "proc_pidpath");
    });
    if (!_SVProcPidPath) return NO;
    char path[0x1000] = {0};
    if (_SVProcPidPath(pid, path, sizeof(path)) < 1) return NO;
    NSString *p = [NSString stringWithUTF8String:path];
    NSBundle *b = [NSBundle bundleWithPath:[p stringByDeletingLastPathComponent]];
    return [b.bundleIdentifier isEqualToString:bundle];
}

// @0x9c18 — 全 pid 表兜底扫描（proc_listallpids）
static int (*_SVProcListAllPids)(pid_t *, size_t);
int _SVFindRunningBundle(NSString *bundle) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        _SVProcListAllPids = (int (*)(pid_t *, size_t))dlsym(RTLD_DEFAULT, "proc_listallpids");
    });
    if (!_SVProcListAllPids) return 0;
    pid_t pids[0x1000];
    int n = _SVProcListAllPids(pids, sizeof(pids));
    if (n < 1) return 0;
    if (n > 0x1000) n = 0x1000;
    for (int i = 0; i < n; i++) {
        if (pids[i] > 0 && _SVProcessMatchesBundle(pids[i], bundle)) return pids[i];
    }
    return 0;
}

// @0x9e50 — sysctl KERN_PROC 取进程启动时刻
id _SVProcessLaunchTime(pid_t pid) {
    int mib[4] = {CTL_KERN, 14 /*KERN_PROC*/, 1 /*KERN_PROC_PID*/, pid};
    struct kinfo_proc kp;
    size_t len = sizeof(kp);
    memset(&kp, 0, len);
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len != sizeof(kp)
        || kp.kp_proc.p_pid != pid || kp.kp_proc.p_stat == 5 /*SZOMB*/) {
        return nil;
    }
    struct timeval tv = kp.kp_proc.p_starttime;
    return [NSNumber numberWithDouble:(double)tv.tv_sec + (double)tv.tv_usec / 1000000.0];
}

// @0x7ee0 — apps 偏好规范化：≤128、去重、bundle≤179、level clamp、mix 默认 true
NSArray *_SVSavedApps(void) {
    id v = _SVRead(SV_KEY_APPS);
    if (![v isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *item in v) {
        if (out.count > 0x7f) break;  // 第 128 项后截断
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *bundle = item[@"bundle"];
        if (![bundle isKindOfClass:[NSString class]] || bundle.length == 0 || bundle.length > 0xb3)
            continue;
        if ([seen containsObject:bundle]) continue;
        [seen addObject:bundle];
        id name = item[@"name"];
        if (![name isKindOfClass:[NSString class]]) name = @"";
        id lv = item[@"level"];
        float level = 1.0f;
        if ([lv respondsToSelector:@selector(floatValue)])
            level = _SVClamp([lv floatValue]);
        BOOL mix = item[@"mix"] ? [(NSNumber *)item[@"mix"] boolValue] : YES;
        [out addObject:@{@"bundle": bundle, @"name": name,
                         @"level": @(level), @"mix": @(mix)}];
    }
    return out;
}

// @0x64d0 — 给合格窗口挂双指下滑手势
void _SVInstallAppSwipe(UIWindow *win) {
    if (!win || win == _SVGestureHUDWindow) return;
    if (win.isHidden || win.alpha <= 0.01 || !win.userInteractionEnabled) return;
    if (win.screen != [UIScreen mainScreen]) return;
    NSString *cls = NSStringFromClass(win.class);
    if ([cls containsString:@"Keyboard"] || [cls containsString:@"TextEffects"]
        || [cls containsString:@"RemoteKeyboard"]) return;
    for (UIGestureRecognizer *g in win.gestureRecognizers)
        if ([g.name isEqualToString:SV_SWIPE_NAME]) return;  // 已装
    SVHUDDownPan *pan = [[SVHUDDownPan alloc] initWithTarget:[SVAppSwipeAction shared]
                                                      action:@selector(handle:)];
    pan.name = SV_SWIPE_NAME;
    pan.minimumNumberOfTouches = 2;
    pan.maximumNumberOfTouches = 2;
    pan.cancelsTouchesInView = NO;
    pan.delaysTouchesBegan = NO;
    pan.delaysTouchesEnded = NO;
    pan.allowedTouchTypes = @[@(UITouchTypeDirect)];
    pan.delegate = [SVAppSwipeAction shared];
    [win addGestureRecognizer:pan];
    // 发版瘦身：每个窗口类只记一次（此前每次建窗都打）
    static NSMutableSet<NSString *> *_SVSwipeInstallLogged;
    if (!_SVSwipeInstallLogged) _SVSwipeInstallLogged = [NSMutableSet set];
    if (![_SVSwipeInstallLogged containsObject:cls]) {
        [_SVSwipeInstallLogged addObject:cls];
        SVDiagLog(@"swipe gesture installed window=%@", cls);
    }
    os_log(OS_LOG_DEFAULT, "HUD swipe installed app=%{public}@ window=%{public}@",
           NSBundle.mainBundle.bundleIdentifier, cls);
}

#pragma mark - SVHUD

// @0x7cd4 — appearanceState 通道发布背景不透明度（×10000 + marker）
void _SVPublishAppearance(void) {
    static int token = -1;
    if (token < 0
        && notify_register_check("com.xx.superVolume/appearanceState", &token) != 0) return;
    notify_set_state(token,
        (int64_t)(0x8000000000000000ULL | (unsigned long)(_SVHUDBackgroundOpacity() * 10000.0)));
}

// @0x7d64 — gestureLandscapeState 通道发布横屏手势开关（实现在 SVGesture.m 的
// _SVGestureStatePublish 同型；此处直接发布偏好值）
int _SVGestureStateToken = -1;
void _SVPublishGestureLandscape(void) {
    if (_SVGestureStateToken < 0
        && notify_register_check("com.xx.superVolume/gestureLandscapeState",
                                 &_SVGestureStateToken) != 0) return;
    id v = _SVRead(SV_KEY_LANDSCAPE);
    notify_set_state(_SVGestureStateToken,
        (int64_t)(0x8000000000000000ULL | (v && [v boolValue] ? 1 : 0)));
}

#pragma mark - 窗口事件观察（改动 A：点空白关闭 + 双指下滑呼出）

// HUD 可见位（SB 发布，应用进程读）：应用进程看不到 SB 的 HUD 窗口，
// 点空白吞并需跨进程知道 HUD 是否在显示。
static int _SVHUDVisibleToken = -1;
static void _SVPublishHUDVisible(BOOL visible) {
    if (_SVHUDVisibleToken < 0
        && notify_register_check(SV_NOTIF_HUD_VISIBLE_STATE.UTF8String,
                                 &_SVHUDVisibleToken) != 0) return;
    notify_set_state(_SVHUDVisibleToken,
        (int64_t)(0x8000000000000000ULL | (visible ? 1 : 0)));
}
static BOOL _SVHUDVisibleChannel(void) {
    static int token = -1;
    if (token < 0 && notify_register_check(SV_NOTIF_HUD_VISIBLE_STATE.UTF8String,
                                           &token) != 0) return NO;
    unsigned long long state = 0;
    if (notify_get_state(token, (uint64_t *)&state) == 0 && (state >> 63) & 1)
        return (state & 1) != 0;
    return NO;
}

// 由 Tweak.xm 的 UIWindow sendEvent: 挂钩转入。观察双指呼出；HUD 可见期胶囊外新按下的
// 触摸关闭 HUD 并整段吞并（不派发给原窗口——关闭手势不再透传触发底层应用，如视频暂停）。
// 为什么不用手势识别器：HUD 窗口只有胶囊条大小，条外的"空白"属于别的窗口；
// 且这台设备上桌面两指触摸被 _UISystemGestureWindow 接走（diag.log 实锤），
// 挂在普通窗口上的识别器永远只看到单指。
static NSHashTable<UITouch *> *_SVSwallowed;  // 吞并中的触摸（weak：UITouch 生命周期短，防指针复用误判）
static BOOL _SVTwoFingerActive;
static UIWindow *_SVTwoFingerWindow;
static CGPoint _SVTwoFingerStart, _SVTwoFingerCur;
static NSTimeInterval _SVTwoFingerLastPost = -1;

// 触摸点是否落在任一胶囊内（胶囊的 accessibilityIdentifier = bundle）
static BOOL _SVTouchInCapsule(UIWindow *hudWindow, UITouch *touch) {
    for (UIView *strip in hudWindow.rootViewController.view.subviews) {
        for (UIView *cap in strip.subviews) {
            if (!cap.accessibilityIdentifier.length) continue;
            if (CGRectContainsPoint(cap.bounds, [touch locationInView:cap])) return YES;
        }
    }
    return NO;
}

// 双指质心结算（仅 SpringBoard 进程：桌面双指只进 _UISystemGestureWindow，识别器不可见；
// 应用进程的呼出走 SVAppSwipeAction 识别器，这里必须跳过防 /open 重复投递）
static void _SVTwoFingerTrack(UIWindow *wnd, NSSet<UITouch *> *touches) {
    // ---- 双指下滑：质心位移 dy>=70 且 |dx|*1.25<dy（阈值同原版） ----
    NSInteger active = 0;
    CGFloat sx = 0, sy = 0;
    for (UITouch *t in touches) {
        if (t.window && t.window != wnd) continue;
        if (t.type != UITouchTypeDirect) continue;
        if (t.phase == UITouchPhaseEnded || t.phase == UITouchPhaseCancelled) continue;
        CGPoint p = [t locationInView:wnd];
        sx += p.x;
        sy += p.y;
        active++;
    }
    if (active >= 2) {
        CGPoint c = CGPointMake(sx / active, sy / active);
        if (!_SVTwoFingerActive) {
            _SVTwoFingerActive = YES;
            _SVTwoFingerWindow = wnd;
            _SVTwoFingerStart = c;
        }
        _SVTwoFingerCur = c;
    } else if (_SVTwoFingerActive && wnd == _SVTwoFingerWindow) {
        _SVTwoFingerActive = NO;  // 已有手指抬起：结算
        CGFloat dx = _SVTwoFingerCur.x - _SVTwoFingerStart.x;
        CGFloat dy = _SVTwoFingerCur.y - _SVTwoFingerStart.y;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (dy >= SV_SWIPE_MIN_DY && fabs(dx) * SV_SWIPE_DX_RATIO < dy
            && !(_SVWindowLandscape(wnd) && !_SVGestureLandscapeEnabled())
            && (_SVTwoFingerLastPost < 0 || now - _SVTwoFingerLastPost >= SV_SWIPE_THROTTLE)) {
            _SVTwoFingerLastPost = now;
            notify_post(SV_NOTIF_OPEN.UTF8String);
        }
    }
}

BOOL _SVObserveWindowEvent(UIWindow *wnd, UIEvent *event) {
    if (!event || event.type != UIEventTypeTouches) return NO;
    NSSet<UITouch *> *touches = event.allTouches;
    if (touches.count == 0) return NO;
    // 应用进程：HUD 在 SpringBoard，胶囊触摸被 HUD 窗口消费根本到不了这里，
    // 看见的新触摸必是"胶囊外"；可见位走 Darwin 通道，关闭经 /close 通知跨进程
    BOOL appMode = (_SVController == nil);
    UIWindow *hudWindow = appMode ? nil : _SVController.window;
    BOOL hudVisible = appMode ? _SVHUDVisibleChannel()
                              : (hudWindow && !hudWindow.isHidden);
    if (!appMode) _SVTwoFingerTrack(wnd, touches);

    // ---- 点空白关闭 + 事件吞并：HUD 可见期胶囊外新按下的触摸 ----
    // 吞并覆盖整个触摸生命周期（began→ended/cancelled）：只吞"结束"会让应用拿到
    // 有 began 无 ended 的半触摸，残留在窗口活动触摸表里污染下一次手势。
    // HUD 显示前已按下的触摸不吞（中途调音量键后继续滚动不受影响）。
    if (!_SVSwallowed) _SVSwallowed = [NSHashTable weakObjectsHashTable];
    BOOL swallow = NO, hideNow = NO;
    for (UITouch *t in touches) {
        if (t.window && t.window != wnd) continue;
        UITouchPhase ph = t.phase;
        if ([_SVSwallowed containsObject:t]) {
            swallow = YES;
            if (ph == UITouchPhaseEnded || ph == UITouchPhaseCancelled)
                [_SVSwallowed removeObject:t];
            continue;
        }
        if (hudVisible && ph == UITouchPhaseBegan && !_SVTouchInCapsule(hudWindow, t)) {
            [_SVSwallowed addObject:t];
            swallow = YES;
            hideNow = YES;
        }
    }
    if (hideNow) {
        _SVTwoFingerActive = NO;  // 吞并的手势不参与双指结算（防抬起时结算又 post open 重弹）
        SVDiagLog(appMode ? @"blank touch swallowed -> post close" : @"blank touch swallowed -> hide");
        if (appMode) notify_post(SV_NOTIF_CLOSE.UTF8String);
        else [_SVController hide];
    }
    return swallow;
}

// @0x18dc8 — 全场景全窗口补装（应用激活/场景激活时刷一遍）
void _SVRefreshAppSwipes(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) _SVInstallAppSwipe(w);
    }
}

// @0x11c98 — 进程内一次：窗口出现/成 key 时立即补装；应用激活时全量刷新
// （SpringBoard 的 refreshLauncher 已有 1s 轮询兜底，这里照原版补齐事件驱动路径）
void _SVStartSwipeObservation(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        NSOperationQueue *main = NSOperationQueue.mainQueue;
        for (NSString *name in @[UIWindowDidBecomeVisibleNotification,
                                 UIWindowDidBecomeKeyNotification]) {
            [nc addObserverForName:name object:nil queue:main usingBlock:^(NSNotification *n) {
                if ([n.object isKindOfClass:[UIWindow class]]) _SVInstallAppSwipe(n.object);
            }];
        }
        for (NSString *name in @[UIApplicationDidBecomeActiveNotification,
                                 UISceneDidActivateNotification]) {
            [nc addObserverForName:name object:nil queue:main usingBlock:^(NSNotification *n) {
                _SVRefreshAppSwipes();
            }];
        }
        _SVRefreshAppSwipes();
    });
}

#pragma mark - SVHUD

@implementation SVHUD

// 调试期自证：白名单条目数（SVDiag.h，排障收尾后移除）
NSUInteger _SVHUDSavedCount(void) { return _SVController ? [_SVController->_entries count] : 0; }

// 调试期：pid → 白名单 bundle（应用侧日志中继用；proc_pidpath 反查 + 缓存）
NSString *_SVBundleForPID(pid_t pid) {
    static NSMutableDictionary<NSNumber *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    NSNumber *key = @(pid);
    NSString *hit = cache[key];
    if (hit) return hit;
    for (NSDictionary *e in _SVController->_entries) {
        NSString *bundle = e[@"bundle"];
        if ([bundle isKindOfClass:[NSString class]] && _SVProcessMatchesBundle(pid, bundle)) {
            cache[key] = bundle;
            return bundle;
        }
    }
    return nil;
}

// @0x5574
- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
        _tokens = [NSMutableDictionary dictionary];
        _levels = [NSMutableDictionary dictionary];
        self.title = @"SuperVolume";
        UIBarButtonItem *close = [[UIBarButtonItem alloc] initWithTitle:SV_STR_CLOSE
            style:0 target:self action:@selector(hide)];
        self.navigationItem.rightBarButtonItem = close;
        [self reloadSettings];
    }
    return self;
}

// @0x5718 — 遗留表格 UI（现役窗口 root 是纯 VC+胶囊条，此路径保留）
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.backgroundView =
        [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:6]];
    self.tableView.separatorStyle = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 8, 0);
    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
    self.tableView.showsVerticalScrollIndicator = NO;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.accessibilityIdentifier = @"SVHUDPanel";
    // 头部：容器 352 宽 + 状态副标签(tag 901) + xmark 关闭钮（略——逐常量见 .c:759-826）
    // 尾部：两行提示 SV_STR_FOOTER2（.c:829-845）
    // 旧行 cell：SVVolumeSlider(tag 900/901 体系)，见 tableView:cellForRowAtIndexPath: @0xf450
}

// @0x6170
- (void)refreshLauncher {
    [self refreshVolumeDisplay];
    [self syncRunningEntries];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            if (w != _window) _SVInstallAppSwipe(w);
    }
}

// @0x6b98 — state = marker | gain*10000 | (active?0x10000) | (mix?bit62)；set+post
- (void)publish:(NSString *)bundle level:(float)level mix:(BOOL)mix active:(BOOL)active {
    NSString *channel = _SVChannel(bundle);
    NSNumber *tokNum = _tokens[channel];
    int token;
    if (!tokNum) {
        int st = notify_register_check(channel.UTF8String, &token);
        if (st != 0) return;
        _tokens[channel] = @(token);
    } else {
        token = tokNum.intValue;
    }
    uint64_t state = SV_STATE_MARKER | (uint64_t)(_SVGainForLevel(level) * SV_STATE_GAIN_SCALE);
    if (active) state |= SV_STATE_ACTIVE;
    if (mix) state |= SV_STATE_MIX;
    if (notify_set_state(token, (int64_t)state) == 0) notify_post(channel.UTF8String);
}

// @0x6e80
- (void)publishAll {
    for (NSDictionary *e in _entries) {
        float level = [(NSNumber *)_levels[e[@"bundle"]] floatValue];
        BOOL mix = [e[@"mix"] boolValue];
        [self publish:e[@"bundle"] level:level mix:mix active:_enabled];
    }
}

// @0x7114（结构化；逐行见 .c:1315-1524）
- (void)reloadSettings {
    CFPreferencesSynchronize((__bridge CFStringRef)SV_DOMAIN,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    _SVPublishAppearance();        // appearanceState ← opacity*10000|marker
    _SVPublishGestureLandscape();
    if (_window && !_window.isHidden) [self renderCapsules];
    NSArray *old = _entries ?: @[];
    _entries = [_SVSavedApps() mutableCopy];
    _enabled = _SVRead(SV_KEY_ENABLED) ? [_SVRead(SV_KEY_ENABLED) boolValue] : NO;
    // 【调试期自证】开关/白名单在 SpringBoard 侧读到了什么（SVDiag.h；排障收尾后移除）
    id rawEnabled = _SVRead(SV_KEY_ENABLED), rawApps = _SVRead(SV_KEY_APPS);
    SVDiagLog(@"reloadSettings enabled=%d raw=%@(%@) savedApps=%lu rawApps=%@(%@) running=%lu",
              _enabled, rawEnabled, NSStringFromClass([rawEnabled class]),
              (unsigned long)_entries.count, rawApps, NSStringFromClass([rawApps class]),
              (unsigned long)_runningEntries.count);
    NSMutableSet *kept = [NSMutableSet set];
    for (NSDictionary *e in _entries) {
        NSString *bundle = e[@"bundle"];
        [kept addObject:bundle];
        _levels[bundle] = e[@"level"];
        [self publish:bundle level:[e[@"level"] floatValue]
                  mix:[e[@"mix"] boolValue] active:_enabled];
        // 保存值同步写 <bundle>/defaults 通道（app 进后台回落时读它）
        [self publish:[bundle stringByAppendingString:SV_CHANNEL_DEF]
                level:[e[@"level"] floatValue]
                  mix:[e[@"mix"] boolValue] active:_enabled];
        // 注册 <bundle>/background 分发（首次，main 队列；app 进后台回落默认增益时，
        // 面板会话级 levels 同步回落 —— @0x1432-1453 + block 23）
        NSString *bgChannel = [_SVChannel(bundle) stringByAppendingString:SV_CHANNEL_BG];
        if (!_tokens[bgChannel]) {
            NSString *bundleCopy = [bundle copy];
            int t = -1;
            if (notify_register_dispatch(bgChannel.UTF8String, &t,
                                         dispatch_get_main_queue(), ^(int tok) {
                    [self backgroundResetDefault:bundleCopy];
                }) == 0) {
                _tokens[bgChannel] = @(t);
            }
        }
    }
    for (NSDictionary *e in old) {           // 移除消失的 app（@0x1487-1502：defaults 清 0 → 主通道 1.0/无 mix）
        if (![kept containsObject:e[@"bundle"]]) {
            NSString *bundle = e[@"bundle"];
            [self publish:[bundle stringByAppendingString:SV_CHANNEL_DEF] level:0 mix:NO active:NO];
            [self publish:bundle level:0 mix:NO active:NO];
            [_levels removeObjectForKey:bundle];
        }
    }
    [self publishAll];
    [self.tableView reloadData];
    if (!_enabled || _entries.count == 0) [self hide];
}

// block 23 @0x8850 — app 进后台回落默认增益：会话级 levels 回落到保存值并重发
- (void)backgroundResetDefault:(NSString *)bundle {
    for (NSDictionary *e in _entries) {
        if ([e[@"bundle"] isEqual:bundle]) {
            _levels[bundle] = e[@"level"];
            [self publish:bundle level:[e[@"level"] floatValue]
                      mix:[e[@"mix"] boolValue] active:_enabled];
            [self refreshVolumeDisplay];
            os_log(OS_LOG_DEFAULT, "background reset default app=%{public}@ gain=%.3f",
                   bundle, [e[@"level"] doubleValue]);
            break;
        }
    }
}

// @0x8990 — 唯一消失途径：一次性 timer 到点 hide（改"点空白关"就在这层叠加）
- (void)resetTimer {
    [_timer invalidate];
    double seconds = _SVHUDDismissSeconds();
    _timer = [NSTimer scheduledTimerWithTimeInterval:seconds target:self
                                            selector:@selector(hide) userInfo:nil repeats:NO];
}

// @0x8c18（核心路径；排序 block 与 foreground µs 精读 .c:2086-2191）
- (void)syncRunningEntries {
    NSMutableArray *running = [NSMutableArray array];
    NSMutableDictionary *launchTimes = [NSMutableDictionary dictionary];
    NSMutableDictionary *foregroundSince = [NSMutableDictionary dictionary];
    double nowUnix = NSDate.date.timeIntervalSince1970;
    double uptime = NSProcessInfo.processInfo.systemUptime;
    for (NSDictionary *e in _entries) {
        NSString *bundle = e[@"bundle"];
        NSString *runChannel = [_SVChannel(bundle) stringByAppendingString:SV_CHANNEL_RUN];
        NSNumber *tokNum = _tokens[runChannel];
        int token;
        if (!tokNum) {
            if (notify_register_check(runChannel.UTF8String, &token) == 0)
                _tokens[runChannel] = @(token);
            else continue;
        } else {
            token = tokNum.intValue;
        }
        // connected 的唯一依据 = /running 信标 pid 存活且进程确为该 bundle（.c:2084-2098）。
        // 信标由 app 进程内的插件上报 → 没注入/没重启就是"待连接"。
        uint64_t state = 0;
        pid_t pid = 0;
        BOOL connected = NO;
        if (notify_get_state(token, (uint64_t *)&state) == 0
            && state != 0 && state < 0x80000000) {
            pid = (pid_t)state;
            if (kill(pid, 0) == 0) connected = _SVProcessMatchesBundle(pid, bundle);
        }
        if (!connected) pid = _SVFindRunningBundle(bundle);  // 兜底扫描：只判"在运行"，不改 connected
        if (pid <= 0 || pid > 0x7fffffff) continue;
        id launch = _SVProcessLaunchTime(pid);
        if (!launch) continue;
        NSMutableDictionary *r = [e mutableCopy];
        r[@"connected"] = @(connected);
        [running addObject:r];
        // 进程启动时刻换算到 uptime 秒（.c:2142-2154）
        double launchUptime = [launch doubleValue] - (nowUnix - uptime);
        launchUptime = MAX(0.0, launchUptime);
        // <bundle>/foreground 通道（µs uptime）不早于进程启动 → foregroundSince（.c:2123-2167）
        NSString *fgChannel = [_SVChannel(bundle) stringByAppendingString:SV_CHANNEL_FG];
        tokNum = _tokens[fgChannel];
        uint64_t fg = 0;
        if (tokNum || notify_register_check(fgChannel.UTF8String, &token) == 0) {
            if (tokNum) token = tokNum.intValue;
            else _tokens[fgChannel] = @(token);
            if (notify_get_state(token, &fg) == 0 && launchUptime <= (double)fg / 1000000.0)
                foregroundSince[bundle] = @((double)fg / 1000000.0);
        }
        launchTimes[bundle] = @(launchUptime);
    }
    // 排序（block @0x9fa8）：有 foreground 的在前；同组按时间升序（有 foreground 的比 foreground 时刻，
    // 否则比启动时刻）；再按 bundle 名
    [running sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSString *ba = a[@"bundle"], *bb = b[@"bundle"];
        id fa = foregroundSince[ba], fb = foregroundSince[bb];
        if ((fa != nil) != (fb != nil)) return fa != nil ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult c = [(fa ?: launchTimes[ba]) compare:(fb ?: launchTimes[bb])];
        return c == NSOrderedSame ? [ba compare:bb] : c;
    }];
    if (![_runningEntries isEqualToArray:running]) {
        _runningEntries = running;
        if (_window && !_window.isHidden) [self renderCapsules];
    }
}

// @0xa5dc — 建窗（SVHUDOverlay，level=Alert+2）→ renderCapsules → makeKeyAndVisible
// → resetTimer → 0.1s volumeTimer。
// 【改动点 A 落位】在此处（或 renderCapsules 末尾）加 root view tap→hide 手势。
- (void)show {
    [self syncRunningEntries];
    if (!_enabled || !UIApplication.sharedApplication.isProtectedDataAvailable) {
        SVDiagLog(@"show skipped enabled=%d protectedData=%d running=%lu", _enabled,
                  UIApplication.sharedApplication.isProtectedDataAvailable,
                  (unsigned long)_runningEntries.count);
        os_log(OS_LOG_DEFAULT, "HUD open skipped enabled=%d protectedData=%d", _enabled,
               UIApplication.sharedApplication.isProtectedDataAvailable);
        return;
    }
    if (!_window) {
        UIWindowScene *scene = nil;
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
            if ([s isKindOfClass:[UIWindowScene class]]
                && ((UIWindowScene *)s).activationState != UISceneActivationStateBackground) {
                scene = (UIWindowScene *)s;
                break;
            }
        if (!scene) { SVDiagLog(@"show skipped: no foreground window scene"); return; }
        _window = [[UIWindow alloc] initWithWindowScene:scene];
        _SVGestureHUDWindow = _window;
        _window.accessibilityIdentifier = @"SVHUDOverlay";
        _window.windowLevel = UIWindowLevelAlert + 2.0;
        _window.backgroundColor = UIColor.clearColor;
        _window.rootViewController = [UIViewController new];
        _window.rootViewController.view.backgroundColor = UIColor.clearColor;
    }
    if (_window.isHidden) {
        for (UIWindow *w in _window.windowScene.windows)
            if (w.isKeyWindow && w != _window) { _previousWindow = w; break; }
    }
    [self renderCapsules];
    [_window makeKeyAndVisible];
    _SVPublishHUDVisible(YES);   // 应用进程点空白吞并的可见位
    [self resetTimer];
    [_volumeTimer invalidate];
    _volumeTimer = [NSTimer timerWithTimeInterval:SV_VOLUME_TIMER_INTERVAL target:self
                                         selector:@selector(refreshVolumeDisplay)
                                         userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_volumeTimer forMode:NSRunLoopCommonModes];
    _openCount++;
    SVDiagLog(@"show ok running=%lu frame=%@ level=%@", (unsigned long)_runningEntries.count,
              NSStringFromCGRect(_window.frame), @(_window.windowLevel));
}

// @0xb27c — 横排竖向胶囊条；透明度改动点 B 在内层 blur/tint 两行
- (void)renderCapsules {
    if (!_window) return;
    // 几何常量取自原版反汇编（slices @0xb4b4/0xba3c/bd14/bebc/bf94/c1dc 的 fmov/ldr 立即数）
    CGRect sceneB = _window.windowScene.coordinateSpace.bounds;
    CGFloat availW = sceneB.size.width - 24.0;
    NSUInteger n = MAX(_runningEntries.count, (NSUInteger)1);
    CGFloat contentW = MIN(availW, (CGFloat)n * SV_CAPSULE_STRIDE);
    CGFloat y = MAX(SV_PANEL_MIN_Y, sceneB.size.height / 2.0 - 155.0);
    // 【改动 A】水平居中（原版 x=8 固定靠左）
    CGFloat x = MAX((sceneB.size.width - contentW) / 2.0, SV_WINDOW_INSET_X);
    _window.frame = CGRectMake(x, y, contentW, SV_PANEL_H);
    _window.layer.cornerRadius = 20.0;
    _window.layer.borderWidth = 0;
    _window.clipsToBounds = YES;
    UIView *root = _window.rootViewController.view;
    root.frame = _window.bounds;
    for (UIView *v in root.subviews) [v removeFromSuperview];

    SVHorizontalStrip *strip = [[SVHorizontalStrip alloc] initWithFrame:root.bounds];
    strip.delaysContentTouches = NO;
    strip.directionalLockEnabled = YES;
    strip.showsHorizontalScrollIndicator = NO;
    CGFloat scrollW = MAX(contentW, (CGFloat)_runningEntries.count * SV_CAPSULE_STRIDE);
    strip.contentSize = CGSizeMake(scrollW, SV_PANEL_H);
    [root addSubview:strip];

    NSUInteger i = 0;
    for (NSDictionary *e in _runningEntries) {
        BOOL connected = [e[@"connected"] boolValue];
        UIVisualEffectView *cap = [[UIVisualEffectView alloc] initWithEffect:nil];
        cap.frame = CGRectMake(i * SV_CAPSULE_STRIDE, 0, SV_CAPSULE_W, SV_CAPSULE_H);
        cap.layer.cornerRadius = SV_CAPSULE_RADIUS;
        cap.clipsToBounds = YES;
        cap.accessibilityIdentifier = e[@"bundle"];      // 桥：levels 字典键
        cap.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
        // 【改动 B】内层 blur：原 style 0xb(=11, SystemThinMaterialLight 浅色限定，
        // 亮内容上近乎全透)→ SystemMaterial 自适应深浅色；同 alpha 下对比度显著提升
        UIVisualEffectView *blur = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        blur.frame = CGRectMake(0, 0, SV_CAPSULE_W, SV_CAPSULE_H);
        blur.alpha = _SVHUDBackgroundOpacity();
        blur.userInteractionEnabled = NO;
        [cap.contentView addSubview:blur];
        // 填充层（tag 910）：frame 由 updateCapsule 按 level 自底向上给出
        UIView *tint = [[UIView alloc] init];
        tint.tag = SV_TAG_TINT;
        // 【改动 B】tint 衬底浓度 ×0.18 → ×0.35（浅色内容上给数字加底）
        tint.backgroundColor = [UIColor colorWithRed:SV_TINT_R green:SV_TINT_G blue:SV_TINT_B
                                               alpha:_SVHUDBackgroundOpacity() * SV_TINT_FACTOR];
        [cap.contentView addSubview:tint];
        // 百分比（tag 911）：原版 frame (1,55,36,24)，胶囊中部
        UILabel *pct = [[UILabel alloc] initWithFrame:CGRectMake(1, 55, 36, 24)];
        pct.tag = SV_TAG_PERCENT;
        pct.textAlignment = NSTextAlignmentCenter;
        pct.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightBold]; // 【改动 B】10→11pt
        pct.adjustsFontSizeToFitWidth = YES;
        pct.minimumScaleFactor = 0.65;
        pct.textColor = UIColor.labelColor;
        [cap.contentView addSubview:pct];
        // 应用图标：原版 frame (9,118,20,20)，胶囊底部
        UIImageView *icon = [[UIImageView alloc] initWithImage:_SVAppIcon(e[@"bundle"])];
        icon.frame = CGRectMake(9, 118, 20, 20);
        icon.layer.cornerRadius = 5.0;
        icon.clipsToBounds = YES;
        [cap.contentView addSubview:icon];
        // 系统音量"系NN"（tag 912）：原版 frame (1,30,36,18)，胶囊顶部
        UILabel *status = [[UILabel alloc] initWithFrame:CGRectMake(1, 30, 36, 18)];
        status.tag = SV_TAG_STATUS;
        status.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightRegular];
        status.textAlignment = NSTextAlignmentCenter;
        status.textColor = UIColor.secondaryLabelColor;
        status.adjustsFontSizeToFitWidth = YES;
        status.userInteractionEnabled = NO;
        [cap.contentView addSubview:status];
        cap.isAccessibilityElement = YES;
        cap.accessibilityLabel = [NSString stringWithFormat:@"%@，%@",
                                  e[@"name"] ?: e[@"bundle"], connected ? @"已连接" : @"待连接"];
        cap.accessibilityHint = connected ? SV_STR_FOOTER1 : SV_STR_FOOTER2;
        if (!connected) {
            // 【改动 C 说明】"待连接"= 已勾选、应用在运行，但该 app 进程里的插件还没上报在线信标
            // （未注入 / 注入后没重启）。原版 frame (1,82,36,18)
            UILabel *pending = [[UILabel alloc] initWithFrame:CGRectMake(1, 82, 36, 18)];
            pending.text = SV_STR_PENDING;
            pending.textAlignment = NSTextAlignmentCenter;
            pending.font = [UIFont systemFontOfSize:10]; // 【改动 B】9→10pt 提可读性
            pending.textColor = [UIColor.labelColor colorWithAlphaComponent:0.75]; // 提亮
            [cap.contentView addSubview:pending];
        }
        UIPanGestureRecognizer *pan =
            [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragCapsule:)];
        [cap addGestureRecognizer:pan];
        UITapGestureRecognizer *doubleTap =
            [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(muteCapsule:)];
        doubleTap.numberOfTapsRequired = 2;
        [doubleTap requireGestureRecognizerToFail:pan];
        [cap addGestureRecognizer:doubleTap];
        UITapGestureRecognizer *tap =
            [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapCapsule:)];
        [tap requireGestureRecognizerToFail:pan];
        [tap requireGestureRecognizerToFail:doubleTap];
        [cap addGestureRecognizer:tap];
        [self updateCapsule:cap];
        [strip addSubview:cap];
        i++;
    }
    strip.contentInsetAdjustmentBehavior = 2;
    // 原版：滚到最右端（胶囊超出面板宽度时露出最后几个）
    strip.contentOffset = CGPointMake(MAX(scrollW - strip.bounds.size.width, 0.0), 0);
    // 空态（.c:3088-3103）：背景 secondarySystemBackgroundColor，文字用默认色（原版不设 textColor）
    if (_runningEntries.count == 0) {
        UILabel *empty = [[UILabel alloc] initWithFrame:root.bounds];
        empty.text = SV_STR_EMPTY;
        empty.numberOfLines = 3;
        empty.textAlignment = NSTextAlignmentCenter;
        empty.font = [UIFont systemFontOfSize:12];
        empty.backgroundColor = UIColor.secondarySystemBackgroundColor;
        empty.layer.cornerRadius = 20.0;
        empty.clipsToBounds = YES;
        [root addSubview:empty];
    }
}

// @0xcd80 — 系统音量变化(>0.001)即 publishAll 重同步 + 刷新全部胶囊
- (void)refreshVolumeDisplay {
    float media = _SVMediaVolume();
    if (!isinf(media) && !isnan(media)
        && (!_hasMediaVolume || fabsf(media - _lastMediaVolume) > 0.001)) {
        _hasMediaVolume = YES;
        _lastMediaVolume = media;
        [self publishAll];
    }
    if (_window && !_window.isHidden) {
        for (UIView *v in _window.rootViewController.view.subviews)
            for (UIView *cap in v.subviews)
                if (cap.accessibilityIdentifier.length && _levels[cap.accessibilityIdentifier])
                    [self updateCapsule:cap];
    }
}

// @0xd838 — 填充自底向上：y=(1-level)*150, h=level*150；%数字；"系…"状态
- (void)updateCapsule:(UIView *)cap {
    float level = _SVClamp([(NSNumber *)_levels[cap.accessibilityIdentifier] floatValue]);
    float media = _SVMediaVolume();
    UIView *tint = [cap viewWithTag:SV_TAG_TINT];
    CGFloat h = level * SV_CAPSULE_H;
    tint.frame = CGRectMake(0, SV_CAPSULE_H - h, cap.bounds.size.width, h);
    UILabel *pct = [cap viewWithTag:SV_TAG_PERCENT];
    pct.text = [NSString stringWithFormat:@"%.0f%%", level * 100.0f];
    UILabel *status = [cap viewWithTag:SV_TAG_STATUS];
    if (isnan(media)) status.text = SV_STR_SYS_NA;
    else status.text = [NSString stringWithFormat:SV_STR_SYS_FMT, media * 100.0f];
    cap.accessibilityValue = isnan(media)
        ? [NSString stringWithFormat:SV_STR_A11Y_NA, level * 100.0f]
        : [NSString stringWithFormat:SV_STR_A11Y_FMT, level * 100.0f, media * 100.0f];
}

// @0xe094 — 双击静音：level=0 重发
- (void)muteCapsule:(UIGestureRecognizer *)gr {
    UIView *cap = gr.view;
    NSString *bundle = cap.accessibilityIdentifier;
    if (!_levels[bundle]) return;
    _levels[bundle] = @0;
    BOOL mix = NO;
    for (NSDictionary *e in _entries)
        if ([e[@"bundle"] isEqual:bundle]) { mix = [e[@"mix"] boolValue]; break; }
    [self publish:bundle level:0 mix:mix active:_enabled];
    [self updateCapsule:cap];
    [self resetTimer];
}

// @0xe4b4 — 单击：点高度设值 level = clamp(1 - y/height)
- (void)tapCapsule:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    UIView *cap = gr.view;
    NSString *bundle = cap.accessibilityIdentifier;
    if (!_levels[bundle] || cap.bounds.size.height <= 0.0) return;
    CGPoint p = [gr locationInView:cap];
    float level = _SVClamp(1.0f - (float)(p.y / cap.bounds.size.height));
    _levels[bundle] = @(level);
    BOOL mix = NO;
    for (NSDictionary *e in _entries)
        if ([e[@"bundle"] isEqual:bundle]) { mix = [e[@"mix"] boolValue]; break; }
    [self publish:bundle level:level mix:mix active:_enabled];
    [self updateCapsule:cap];
    [self resetTimer];
}

// @0xea4c — 拖动：增量 dy/150；began 时停 timer，ended/cancelled 恢复
- (void)dragCapsule:(UIPanGestureRecognizer *)gr {
    UIView *cap = gr.view;
    NSString *bundle = cap.accessibilityIdentifier;
    if (!_levels[bundle]) return;
    if (gr.state == UIGestureRecognizerStateBegan) {
        [_timer invalidate];
        os_log(OS_LOG_DEFAULT, "HUD drag began app=%{public}@ gain=%.3f", bundle,
               [(NSNumber *)_levels[bundle] doubleValue]);
    }
    CGPoint t = [gr translationInView:cap];
    float base = _SVClamp([(NSNumber *)_levels[bundle] floatValue]);
    float level = _SVClamp(base - (float)(t.y / SV_CAPSULE_H));
    [gr setTranslation:CGPointZero inView:cap];
    _levels[bundle] = @(level);
    BOOL mix = NO;
    for (NSDictionary *e in _entries)
        if ([e[@"bundle"] isEqual:bundle]) { mix = [e[@"mix"] boolValue]; break; }
    [self publish:bundle level:level mix:mix active:_enabled];
    [self updateCapsule:cap];
    if (gr.state == UIGestureRecognizerStateEnded
        || gr.state == UIGestureRecognizerStateCancelled) {
        [self resetTimer];
        os_log(OS_LOG_DEFAULT, "HUD capsule adjusted app=%{public}@ gain=%.3f", bundle, level);
    }
}

// @0xf140
- (void)hide {
    _SVPublishHUDVisible(NO);
    [_volumeTimer invalidate]; _volumeTimer = nil;
    [_timer invalidate]; _timer = nil;
    BOOL wasKey = _window.isKeyWindow;
    _window.hidden = YES;
    if (wasKey) [_previousWindow makeKeyWindow];
    [self refreshLauncher];
}

// 遗留表格 UI 的滑条回调（@0x102b0/0x10324/0x105a8）
- (void)begin:(id)sender { [_timer invalidate]; }
- (void)slide:(id)sender {
    // 旧行 UISlider：读 value 写 levels、publish、刷新 viewWithTag(900) 文本（.c:4309-4338）
}
- (void)end:(id)sender { [self slide:sender]; [self resetTimer]; }

// @0x10790 / @0x108c0（readonly 访问器，供 SpringBoard 侧音量键观察者用）
- (UIWindow *)window { return _window; }
- (BOOL)isEnabled { return _enabled; }

// 遗留表格数据源：cellForRowAtIndexPath @0xf450 完整体（SVVolumeSlider 行）TODO 转写；
// 此最小实现保证遗留 UI（从不入窗）reloadData 不缺协议方法
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    static NSString *reuse = @"SVLegacyRow";
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:reuse]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                  reuseIdentifier:reuse];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.clearColor;
    NSDictionary *e = _runningEntries.count > (NSUInteger)ip.row
        ? _runningEntries[ip.row] : nil;
    cell.textLabel.text = (e[@"name"] ?: e[@"bundle"]) ?: @"";
    return cell;
}

@end
