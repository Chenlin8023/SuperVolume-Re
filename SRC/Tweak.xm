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

// 【改动 A】窗口事件观察挂钩：SpringBoard 所有窗口的触摸都经过 UIWindow sendEvent:。
// 只在原实现之前做观察（见 SVHUD.m _SVObserveWindowEvent），事件照常派发。
static void (*_SVOrigSendEvent)(id, SEL, UIEvent *);
static void _SVObserveSendEvent(UIWindow *wnd, SEL _cmd, UIEvent *event) {
    _SVObserveWindowEvent(wnd, event);
    _SVOrigSendEvent(wnd, _cmd, event);
}
static void SVInstallWindowEventObserver(void) {
    Class cls = objc_getClass("UIWindow");
    // 类不存在就不挂钩：原实现指针为空时再挂钩会让所有窗口事件无人处理
    if (cls) MSHookMessageEx(cls, @selector(sendEvent:), (IMP)_SVObserveSendEvent, (IMP *)&_SVOrigSendEvent);
}

// 【改动 A】音量按键：三条来源汇到 SVVolumeSummon（选择器名取自设备 probe 日志，
// 音量已到最大/最小时按键不产生音量变化也能呼出）
static void (*_SVOrigVolumeButton)(id, SEL, NSInteger, BOOL);
static void _SVHookVolumeButton(id self, SEL _cmd, NSInteger type, BOOL down) {
    if (down) SVVolumeSummon(@"SBVolumeControl");
    _SVOrigVolumeButton(self, _cmd, type, down);
}
static void (*_SVOrigVolumeInc)(id, SEL, id);
static void (*_SVOrigVolumeDec)(id, SEL, id);
static void _SVHookVolumeInc(id self, SEL _cmd, id sender) {
    SVVolumeSummon(@"hardkey.inc");
    _SVOrigVolumeInc(self, _cmd, sender);
}
static void _SVHookVolumeDec(id self, SEL _cmd, id sender) {
    SVVolumeSummon(@"hardkey.dec");
    _SVOrigVolumeDec(self, _cmd, sender);
}
static void SVInstallVolumeButtonHooks(void) {
    Class ctrl = objc_getClass("SBVolumeControl");
    SEL sel = @selector(handleVolumeButtonWithType:down:);
    if (ctrl && [ctrl instancesRespondToSelector:sel])
        MSHookMessageEx(ctrl, sel, (IMP)_SVHookVolumeButton, (IMP *)&_SVOrigVolumeButton);
    else
        SVDiagLog(@"volume button hook skipped (SBVolumeControl)");
    // 硬键动作对象：本机 probe 实锤存在 volumeIncreasePress:/volumeDecreasePress:
    Class btn = objc_getClass("SBVolumeHardwareButton");
    SEL inc = @selector(volumeIncreasePress:), dec = @selector(volumeDecreasePress:);
    if (btn && [btn instancesRespondToSelector:inc])
        MSHookMessageEx(btn, inc, (IMP)_SVHookVolumeInc, (IMP *)&_SVOrigVolumeInc);
    if (btn && [btn instancesRespondToSelector:dec])
        MSHookMessageEx(btn, dec, (IMP)_SVHookVolumeDec, (IMP *)&_SVOrigVolumeDec);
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
                _SVStartSwipeObservation();   // 原版：窗口出现/成 key/应用激活即补装双指手势
                SVDiagLog(@"springboard branch ready controller=%p enabled=%d entries=%lu",
                          _SVController, _SVController.isEnabled,
                          (unsigned long)_SVHUDSavedCount());
                int tok;
                notify_register_dispatch(SV_NOTIF_CHANGED.UTF8String, &tok,
                    dispatch_get_main_queue(), ^(int t) {
                        SVDiagLog(@"notify changed -> reloadSettings");
                        [_SVController reloadSettings];
                    });
                // 应用侧调试中继（沙盒 app 写不了共享日志；事件码经 notify state 带过来，
                // 每个事件一个独立 notify 名 <relay>.<event>，防相邻事件覆盖 state 槽）
                for (uint32_t ev = 1; ev <= 15; ev++) {
                    NSString *relayName =
                        [NSString stringWithFormat:@"%@.%u", SVDIAG_RELAY_NAME, ev];
                    notify_register_dispatch(relayName.UTF8String, &tok,
                        dispatch_get_main_queue(), ^(int t) {
                            unsigned long long s = 0;
                            if (notify_get_state(t, &s) == 0 && (s >> 63) & 1)
                                SVDiagRelayLog(s, _SVBundleForPID((pid_t)(s & 0x1FFFF)));
                        });
                }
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
                // 【调试期自证】多指触摸观察 + 音量键钩子（SVDiag.h；排障收尾后移除）
                SVInstallWindowEventObserver();
                SVInstallVolumeButtonHooks();
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                               dispatch_get_main_queue(), ^{ SVLogVolumeButtonSelectors(); });
                // ProtectedDataWillBecomeUnavailable（block 333，体 TODO）
            });
        } else if ([bundle isEqualToString:@"wiki.qaq.apelin"]
                   || [bundle isEqualToString:@"com.apple.Preferences"]) {
            return;  // 惰性进程（@0x4927-0x4928）
        } else {
            // 音频引擎分支：全部在 AudioHooks.m
            // 沙盒应用写不了共享日志目录，兜底路径只会把文件丢进应用容器 → 关掉文件日志，
            // 自证改走 SVDiagRelay 事件码（SpringBoard 收录进 diag.log）
            SVDiagSetFileLogging(NO);
            _SVBundle = bundle;
            _SVForcePCM = [bundle isEqualToString:@"com.soda.music"];
            SVAudioEngineInstall();
        }
    }
}
