// Tweak.xm — 进程分派入口（复原自 _SVInitialize @0x10be4）
// 音频引擎/钩子安装全部在 AudioHooks.m；HUD 引擎在 SVHUD.m；面板在 SVRootListController.m

#import "SuperVolume.h"
#import "SVHUD.h"
#import "AudioHooks.h"
#import "SVDiag.h"
#import <objc/runtime.h>

// 【改动 A】音量变化 → 呼出的统一入口：HUD 关着→post /open；开着→只续命
static void SVVolumeSummon(NSString *reason) {
    BOOL enabled = _SVController.isEnabled;
    UIWindow *w = _SVController.window;
    SVDiagLog(@"volume summon source=%@ enabled=%d hidden=%d", reason, enabled, w.isHidden);
    if (!enabled) return;
    if (!w || w.isHidden) notify_post(SV_NOTIF_OPEN.UTF8String);
    else [_SVController resetTimer];
}

// 【调试期自证】UIWindow sendEvent 里出现 ≥2 根手指时记录——判定双指触摸是否到达 SpringBoard 窗口
static void (*_SVOrigSendEvent)(id, SEL, UIEvent *);
static void _SVProbeSendEvent(UIWindow *wnd, SEL _cmd, UIEvent *event) {
    NSSet *touches = event.allTouches;
    if (touches.count >= 2) {
        static NSTimeInterval last = -1;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - last >= 0.5) {
            last = now;
            UITouch *t = touches.anyObject;
            SVDiagLog(@"multi-touch count=%lu window=%@ view=%@", (unsigned long)touches.count,
                      NSStringFromClass(t.window.class), NSStringFromClass(t.view.class));
        }
    }
    _SVOrigSendEvent(wnd, _cmd, event);
}
static void SVInstallTouchProbe(void) {
    Class cls = objc_getClass("UIWindow");
    // 类不存在就不挂钩：原实现指针为空时再挂钩会让所有窗口事件无人处理
    if (cls) MSHookMessageEx(cls, @selector(sendEvent:), (IMP)_SVProbeSendEvent, (IMP *)&_SVOrigSendEvent);
}

// 【调试期自证】把 SpringBoard 里音量按键相关类的方法名写进日志（设备上的真名，不凭记忆写）
static void SVLogVolumeButtonSelectors(void) {
    for (NSString *cls in @[@"SBLockHardwareButtonActions", @"SBVolumeHardwareButton",
                            @"SBVolumeControl", @"SBVolumeHUDSettings"]) {
        Class c = objc_getClass(cls.UTF8String);
        if (!c) { SVDiagLog(@"probe class %@ absent", cls); continue; }
        unsigned n = 0;
        Method *ms = class_copyMethodList(c, &n);
        NSMutableArray *names = [NSMutableArray array];
        for (unsigned i = 0; i < n; i++) {
            NSString *s = NSStringFromSelector(method_getName(ms[i]));
            if ([s rangeOfString:@"volume" options:NSCaseInsensitiveSearch].location != NSNotFound)
                [names addObject:s];
        }
        free(ms);
        SVDiagLog(@"probe %@ volume methods: %@", cls, [names componentsJoinedByString:@" | "]);
    }
}

%ctor {
    @autoreleasepool {
        NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
        // 【调试期自证】ctor 是否执行/版本门是否放行（SVDiag.h；排障收尾后整段移除）
        SVDiagSetTag(@"dylib");
        SVDiagLog(@"ctor enter bundle=%@ version=%ld.%ld.%ld", NSBundle.mainBundle.bundleIdentifier,
                  (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion);
        BOOL unsupported =
            (v.majorVersion < 16 || v.majorVersion > 17)
            || (v.majorVersion == 17 && (v.minorVersion > 3
                || (v.minorVersion == 3 && v.patchVersion > 1)));
        if (unsupported) {
            SVDiagLog(@"ctor exit: version gate");
            return;  // 16.0–17.3.1 之外不启用（@0x4753 版本门）
        }

        _SVLog = os_log_create("com.xx.supervolume", "runtime");
        os_log(_SVLog, "LurosLoaded %{public}s", "da56d5f3-8316-4d77-bdc2-049a82d62e7a");

        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        if (bundle.length == 0) {
            SVDiagLog(@"ctor exit: empty bundle id");
            return;
        }
        SVDiagSetTag([NSString stringWithFormat:@"dylib:%@", bundle]);

        if ([bundle isEqualToString:@"com.apple.springboard"]) {
            // HUD 宿主分支（block 304/341）
            dispatch_async(dispatch_get_main_queue(), ^{
                _SVController = [[SVHUD alloc] init];
                SVDiagLog(@"springboard branch ready controller=%p enabled=%d entries=%lu",
                          _SVController, _SVController.isEnabled,
                          (unsigned long)_SVHUDSavedCount());
                int tok;
                notify_register_dispatch(SV_NOTIF_CHANGED.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) {
                        SVDiagLog(@"notify changed -> reloadSettings");
                        [_SVController reloadSettings];
                    });
                notify_register_dispatch(SV_NOTIF_OPEN.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) {
                        SVDiagLog(@"notify open -> show");
                        [_SVController show];
                    });
                notify_register_dispatch(SV_NOTIF_FOREGROUND_CHANGED.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) { [_SVController syncRunningEntries]; });
                notify_register_dispatch(SV_NOTIF_HELLO.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) { [_SVController publishAll]; });
                notify_register_dispatch(SV_NOTIF_GESTURE_CHANGED.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) { /* _SVPublishGestureLandscape @0x7d64 */ });
                notify_register_dispatch(SV_NOTIF_APPEARANCE_CHANGED.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) { /* _SVPublishAppearance @0x7cd4 */ });
                notify_register_dispatch(SV_NOTIF_DEBUG_SWEEP.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) { /* debug sweep */ });
                [_SVController refreshLauncher];
                NSTimer *t = [NSTimer timerWithTimeInterval:SV_LAUNCHER_TIMER_INTERVAL
                    target:_SVController selector:@selector(refreshLauncher)
                    userInfo:nil repeats:YES];
                [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
                SVDiagLog(@"springboard observers registered diagPath=%@", SVDiagActivePath());
                // 【改动 A】系统音量键呼出：HUD 关着→呼出；开着→仅续命（音量键继续调系统音量看"系"读数）。
                // 两条独立来源汇到 SVVolumeSummon：
                //   ① AVSystemController 的 NSNotification（设备现役插件的成熟用法；两个已知名字都监听）
                //   ② 0.2s 轮询系统媒体音量（不依赖通知名；控制中心拖动同样触发）
                for (NSString *name in @[@"AVSystemController_SystemVolumeDidChangeNotification",
                                          @"AVSystemController_VolumeDidChangeNotification"]) {
                    [NSNotificationCenter.defaultCenter
                        addObserverForName:name
                        object:nil queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *n) { SVVolumeSummon(n.name); }];
                }
                __block float pollLast = NAN;
                NSTimer *poll = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
                    float v = _SVMediaVolume();
                    if (isnan(v) || isinf(v)) return;
                    if (!isnan(pollLast) && fabsf(v - pollLast) > 0.0005f) {
                        SVDiagLog(@"volume poll change %.3f -> %.3f", pollLast, v);
                        SVVolumeSummon(@"poll");
                    }
                    pollLast = v;
                }];
                [NSRunLoop.mainRunLoop addTimer:poll forMode:NSRunLoopCommonModes];
                // 【调试期自证】多指触摸观察 + 音量键类的方法名探测（SVDiag.h；排障收尾后移除）
                SVInstallTouchProbe();
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                               dispatch_get_main_queue(), ^{ SVLogVolumeButtonSelectors(); });
                // ProtectedDataWillBecomeUnavailable（block 333，体 TODO）
            });
        } else if ([bundle isEqualToString:@"wiki.qaq.apelin"]
                   || [bundle isEqualToString:@"com.apple.Preferences"]) {
            return;  // 惰性进程（@0x4927-0x4928）
        } else {
            // 音频引擎分支：全部在 AudioHooks.m
            _SVBundle = bundle;
            _SVForcePCM = [bundle isEqualToString:@"com.soda.music"];
            SVAudioEngineInstall();
        }
    }
}
