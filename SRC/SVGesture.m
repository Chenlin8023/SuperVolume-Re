// SVGesture.m — 手势组件实现（复原自 decompiled/SuperVolume.arm64.c）
//   SVHUDDownPan @0x4000-0x4818 / SVAppSwipeAction @0x4850-0x5324 / 
//   SVHorizontalStrip @0x539c / SVVolumeSlider @0x54d4 / 
//   _SVGestureStateRead @0x185f8 / _SVGestureStatePublish @0x1876c
// 【改动 A 未触碰】呼出手势阈值保持原版：双指下滑 dy≥70 && |dx|×1.25<dy

#import "SuperVolume.h"
#import "SVHUD.h"
#import "SVDiag.h"
#import <notify.h>
#import <UIKit/UIKit.h>

#pragma mark - 手势开关状态通道（@0x185f8 / @0x1876c）

static int _SVGestureLandscapeToken = -1;

// @0x185f8 — 惰性注册 + 读 marker|bit0
static BOOL _SVGestureStateRead(NSString *channel, int *token) {
    if (*token < 0) {
        int t = -1;
        if (notify_register_check(channel.UTF8String, &t) != 0) return NO;
        *token = t;
    }
    unsigned long long state = 0;
    if (notify_get_state(*token, (uint64_t *)&state) == 0 && (state >> 63) & 1)
        return (state & 1) != 0;
    return NO;
}

// @0x1876c
static int _SVGestureStatePublish(NSString *channel, int *token, BOOL value) {
    if (*token < 0) {
        int t = -1;
        int st = notify_register_check(channel.UTF8String, &t);
        if (st != 0) return st;
        *token = t;
    }
    return notify_set_state(*token,
        (int64_t)(0x8000000000000000ULL | (value ? 1 : 0)));
}

// @0x4914 — 横屏判定：窗口所在 scene 的 effectiveGeometry.interfaceOrientation ∈ {3,4}
// （原版经 _UIInterfaceOrientationIsLandscape：LandscapeRight=3 / LandscapeLeft=4）
BOOL _SVWindowLandscape(UIWindow *window) {
    UIWindowScene *scene = window.windowScene;
    if (!scene) return NO;
    UIInterfaceOrientation o = scene.effectiveGeometry.interfaceOrientation;
    return o == UIInterfaceOrientationLandscapeLeft || o == UIInterfaceOrientationLandscapeRight;
}

// 呼出总开关 = appearanceState 通道的 gestureLandscapeState 位
BOOL _SVGestureLandscapeEnabled(void) {
    static int token = -1;
    return _SVGestureStateRead(@"com.xx.superVolume/gestureLandscapeState", &token);
}

#pragma mark - SVHUDDownPan（2 指下滑识别器，原版带触摸跟踪日志）

@implementation SVHUDDownPan

@synthesize sv_requested = _sv_requested;

// @0x40a8
- (void)reset {
    [super reset];
    self.sv_requested = NO;
}

// @0x4000 / @0x4054 — 不干预互斥关系（原版返回 NO/NO 让系统仲裁）
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)prevented { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }

// @0x4100 — began 时清请求位（体 TODO：touchesMoved 跟踪日志 .c:4210 区）
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    SVDiagLog(@"pan touchesBegan touches=%lu eventTouches=%lu window=%@ state=%ld",
              (unsigned long)touches.count, (unsigned long)event.allTouches.count,
              NSStringFromClass(self.view.class), (long)self.state);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    SVDiagLog(@"pan touchesEnded state=%ld", (long)self.state);
}

// @0x4608
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    SVDiagLog(@"pan touchesCancelled state=%ld", (long)self.state);
}

@end

#pragma mark - SVAppSwipeAction（呼出判定 + 通知发射）

@implementation SVAppSwipeAction

// @0x4a4c — 单例（dispatch_once）
+ (instancetype)shared {
    static SVAppSwipeAction *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[SVAppSwipeAction alloc] init]; });
    return shared;
}

// @0x4850 — 横屏窗口且"横屏手势"开关关 → 不接收（识别器压根不启动，避免横屏游戏误触）
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch {
    UIWindow *w = touch.window ?: (UIWindow *)touch.view;
    if (_SVWindowLandscape(w) && !_SVGestureLandscapeEnabled()) return NO;
    return YES;
}

// @0x4b10 — 核心判定：ended && dy≥70 && |dx|×1.25<dy → 横屏门 → 0.5s 节流 → /open
- (void)handle:(SVHUDDownPan *)gr {
    UIGestureRecognizerState st = gr.state;
    if (st != UIGestureRecognizerStateBegan && st != UIGestureRecognizerStateChanged
        && st != UIGestureRecognizerStateEnded) return;
    CGPoint t = [gr translationInView:gr.view];
    if (st == UIGestureRecognizerStateBegan || st == UIGestureRecognizerStateEnded) {
        os_log(OS_LOG_DEFAULT,
               "HUD swipe motion app=%{public}@ state=%ld dx=%.1f dy=%.1f touches=%lu",
               NSBundle.mainBundle.bundleIdentifier, (long)st, t.x, t.y,
               (unsigned long)gr.numberOfTouches);
    }
    if (st == UIGestureRecognizerStateBegan) {
        SVDiagLog(@"swipe began window=%@ touches=%lu dx=%.1f dy=%.1f",
                  NSStringFromClass(gr.view.class), (unsigned long)gr.numberOfTouches, t.x, t.y);
        return;
    }
    if (st != UIGestureRecognizerStateEnded) return;
    SVDiagLog(@"swipe ended dx=%.1f dy=%.1f touches=%lu requested=%d", t.x, t.y,
              (unsigned long)gr.numberOfTouches, gr.sv_requested);
    if (gr.sv_requested) return;
    if (!(t.y >= SV_SWIPE_MIN_DY && fabs(t.x) * SV_SWIPE_DX_RATIO < t.y)) return;
    gr.sv_requested = YES;
    if (!UIApplication.sharedApplication.isProtectedDataAvailable) {
        SVDiagLog(@"swipe dropped: protected data unavailable"); return;
    }
    // 横屏门：横屏窗口 && 总开关关 → 忽略
    BOOL landscape = _SVWindowLandscape(gr.view.window);
    if (landscape && !_SVGestureLandscapeEnabled()) {
        os_log(OS_LOG_DEFAULT, "HUD swipe ignored landscape app=%{public}@ (switch off)",
               NSBundle.mainBundle.bundleIdentifier);
        return;
    }
    static NSTimeInterval lastPost = -1.0;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (lastPost >= 0.0 && now - lastPost < SV_SWIPE_THROTTLE) return;
    lastPost = now;
    SVDiagLog(@"swipe accepted -> post open");
    notify_post(SV_NOTIF_OPEN.UTF8String);
    os_log(OS_LOG_DEFAULT, "HUD swipe request app=%{public}@ status=%u",
           NSBundle.mainBundle.bundleIdentifier, 0);
}

// @0x5234 / @0x52ac / @0x5324 — 与系统手势共存
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
    shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
    shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}

@end

#pragma mark - SVHorizontalStrip（胶囊横滚容器：竖向手势让位）

@implementation SVHorizontalStrip

// @0x539c — 自己的 pan 只在横向速度占优时启动（竖向让给胶囊拖动）
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr {
    if (gr == self.panGestureRecognizer) {
        CGPoint v = [self.panGestureRecognizer velocityInView:self];
        if (fabs(v.x) <= fabs(v.y)) return NO;
    }
    return [super gestureRecognizerShouldBegin:gr];
}

@end

#pragma mark - SVVolumeSlider（遗留表格 UI 的窄轨滑条）

@implementation SVVolumeSlider

// @0x54d4 — 轨道居中 8pt 高
- (CGRect)trackRectForBounds:(CGRect)bounds {
    CGRect track = [super trackRectForBounds:bounds];
    track.origin.y = (bounds.size.height - 8.0) / 2.0;
    track.size.height = 8.0;
    return track;
}

@end
