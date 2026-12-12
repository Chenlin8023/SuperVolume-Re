// Tweak.xm — 进程分派入口（复原自 _SVInitialize @0x10be4）
// 音频引擎/钩子安装全部在 AudioHooks.m；HUD 引擎在 SVHUD.m；面板在 SVRootListController.m

#import "SuperVolume.h"
#import "SVHUD.h"
#import "AudioHooks.h"
#import "SVDiag.h"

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
                // 【改动 A】系统音量键呼出：私有音量变化通知（音量键/控制中心都会触发）。
                //   HUD 关着→呼出；开着→仅续命（音量键继续调系统音量看"系"读数）
                // 通知名修正：实测设备上生效的是 AVSystemController_SystemVolumeDidChangeNotification
                //   （另一名字全盘只见于本工程旧写法）；两个都监听，去重靠"已显示则只续命"
                for (NSString *name in @[@"AVSystemController_SystemVolumeDidChangeNotification",
                                          @"AVSystemController_VolumeDidChangeNotification"]) {
                [NSNotificationCenter.defaultCenter
                    addObserverForName:name
                    object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *n) {
                        SVDiagLog(@"volume notification %@ enabled=%d hidden=%d", n.name,
                                  _SVController.isEnabled, _SVController.window.isHidden);
                        if (!_SVController.isEnabled) return;
                        UIWindow *w = _SVController.window;
                        if (!w || w.isHidden) {
                            notify_post(SV_NOTIF_OPEN.UTF8String);
                        } else {
                            [_SVController resetTimer];
                        }
                    }];
                }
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
