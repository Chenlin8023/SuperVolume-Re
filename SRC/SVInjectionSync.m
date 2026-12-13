// SVInjectionSync.c — 注入白名单同步守护进程（完整复原）
// 真值：decompiled/SVInjectionSync.arm64.c（entry @0x4000 / _SVSyncFilter @0x4244 /
//       _SVSyncPreferencesPath @0x5374 / _SVSyncFilterPath @0x5390 /
//       _ApelinBootstrapPath @0x5470 / _ApelinBootstrapRoot @0x5554）
// 运行形态：/usr/libexec/SVInjectionSync，root LaunchDaemon（RunAtLoad+KeepAlive+Throttle 10）
// 内嵌 entitlements（重签名必须保留，否则 TweakInject 路径不可写）：
//   platform-application / com.apple.private.security.no-sandbox /
//   com.apple.private.security.storage.AppBundles / …AppDataContainers /
//   com.apple.private.security.container-required=false

#import <Foundation/Foundation.h>
#import <os/log.h>
#import <notify.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <unistd.h>
#import <sys/stat.h>
#import "SVDiag.h"

#define SYNC_PREFS_REL  @"/var/mobile/Library/Preferences/com.xx.superVolume.plist"
#define SYNC_FILTER_REL @"/usr/lib/TweakInject/SuperVolume.plist"
#define SYNC_BASELINE_SPRINGBOARD @"com.apple.springboard"
#define SYNC_EXCLUDED_APELIN      @"wiki.qaq.apelin"       // jbroot 助手进程，禁入 filter
#define SYNC_EXCLUDED_PREFS       @"com.apple.Preferences"
#define SYNC_BUNDLE_ALLOWED       @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"
#define SYNC_MAX_APPS             128   // 0x80：第 129 项触发整轮拒绝
#define SYNC_BUNDLE_MAX_LEN       179   // 0xb3

static os_log_t _SVSyncLog;
static NSArray *_SVLastBundles;
static NSString *_ApelinBootstrapRoot_root;
static BOOL _SVSyncLastLogged;
static dispatch_once_t _ApelinBootstrapRoot_once;

// @0x5554 + block @0x55cc — dladdr 自身映像 → 路径按 "/" 切 → 找 ".jbroot-" 前缀分量
// → 取到该分量为止的前缀 join 回来（roothide jbroot 根；不写死 /var/jb —— AGENTS 硬规则 4）
static NSString *ApelinBootstrapRoot(void) {
    dispatch_once(&_ApelinBootstrapRoot_once, ^{
        // 锚点必须在自身映像内：先前误传栈上局部变量地址，dladdr 解析不到 →
        // jbroot 根恒空 → 过滤清单永不更新（diag.log "bootstrap root unresolved" 实锤）。
        // 原版用二进制内的静态符号；这里用自身函数地址，等价且不依赖额外符号。
        Dl_info info;
        if (dladdr((void *)&ApelinBootstrapRoot, &info) && info.dli_fname) {
            NSString *self_path = [NSString stringWithUTF8String:info.dli_fname];
            NSArray *parts = [self_path componentsSeparatedByString:@"/"];
            for (NSUInteger i = 0; i < parts.count; i++) {
                if ([parts[i] hasPrefix:@".jbroot-"]) {
                    _ApelinBootstrapRoot_root =
                        [[parts subarrayWithRange:NSMakeRange(0, i + 1)]
                            componentsJoinedByString:@"/"];
                    return;
                }
            }
        }
        SVDiagLog(@"bootstrap root unresolved self=%s", info.dli_fname ?: "(null)");
    });
    return _ApelinBootstrapRoot_root;
}

// @0x5470
static NSString *ApelinBootstrapPath(NSString *relative) {
    NSString *root = ApelinBootstrapRoot();
    return root ? [root stringByAppendingString:relative] : nil;
}

// @0x5374
static NSString *SVSyncPreferencesPath(void) {
    return ApelinBootstrapPath(SYNC_PREFS_REL);
}

// @0x5390
static NSString *SVSyncFilterPath(void) {
    return ApelinBootstrapPath(SYNC_FILTER_REL);
}

// @0x4244 — 读 apps → 校验 → 原子重写 TweakInject filter（不变则跳过写盘）
// 【偏离原版的止血开关】总开关(enabled)关 → 白名单全部暂不注入，filter 收回为仅
// SpringBoard：已注入的应用重启后即脱离插件，等于 GUI 级紧急止损（白名单页二期才有增删）。
static void SVSyncFilter(void) {
    @autoreleasepool {
        NSString *prefPath = SVSyncPreferencesPath();
        NSDictionary *prefs = prefPath ? [NSDictionary dictionaryWithContentsOfFile:prefPath] : nil;
        id apps = prefs[@"apps"];
        id enabledVal = prefs[@"enabled"];
        if (!apps) {
            // 回退：CFPreferences 以 mobile 用户身份读（root daemon 无 user session）
            CFPreferencesSynchronize((__bridge CFStringRef)@"com.xx.superVolume",
                                     (__bridge CFStringRef)@"mobile", kCFPreferencesAnyHost);
            apps = CFBridgingRelease(CFPreferencesCopyValue(
                (__bridge CFStringRef)@"apps",
                (__bridge CFStringRef)@"com.xx.superVolume",
                (__bridge CFStringRef)@"mobile", kCFPreferencesAnyHost));
            if (!enabledVal)
                enabledVal = CFBridgingRelease(CFPreferencesCopyValue(
                    (__bridge CFStringRef)@"enabled",
                    (__bridge CFStringRef)@"com.xx.superVolume",
                    (__bridge CFStringRef)@"mobile", kCFPreferencesAnyHost));
        }
        if (!apps) {
            os_log_error(_SVSyncLog, "preferences unavailable; retaining injection filter");
            SVDiagLog(@"prefs unavailable path=%@", prefPath);
            return;
        }
        if (![apps isKindOfClass:[NSArray class]]) {
            os_log_error(_SVSyncLog, "invalid apps value; retaining injection filter");
            SVDiagLog(@"apps invalid class=%@", NSStringFromClass([apps class]));
            return;
        }

        NSMutableSet *bundles = [NSMutableSet setWithObject:SYNC_BASELINE_SPRINGBOARD];
        NSCharacterSet *allowed = [NSCharacterSet
            characterSetWithCharactersInString:SYNC_BUNDLE_ALLOWED];
        NSCharacterSet *banned = allowed.invertedSet;
        BOOL injectApps = enabledVal ? [enabledVal boolValue] : YES;
        if (!injectApps) {
            SVDiagLog(@"master switch off -> filter baseline only");
            os_log_error(_SVSyncLog, "master switch off; injection filter baseline only");
        } else {
        for (id item in apps) {
            if (bundles.count > SYNC_MAX_APPS) return;  // 超限：整轮放弃
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *bundle = item[@"bundle"];
            if (![bundle isKindOfClass:[NSString class]]
                || bundle.length == 0 || bundle.length > SYNC_BUNDLE_MAX_LEN
                || [bundle rangeOfCharacterFromSet:banned].location != NSNotFound
                || [bundle isEqual:SYNC_EXCLUDED_APELIN]
                || [bundle isEqual:SYNC_EXCLUDED_PREFS]) {
                continue;  // 非法或排除名单 → 跳过该条
            }
            [bundles addObject:bundle];
        }
        }
        NSArray *sorted = [[bundles allObjects] sortedArrayUsingSelector:@selector(compare:)];

        NSString *filterPath = SVSyncFilterPath();
        if (!filterPath) {
            os_log_error(_SVSyncLog, "bootstrap path unavailable");
            return;
        }
        // 现状校验：lstat 必须是普通文件且属主 root（防软链劫持）
        const char *cpath = filterPath.fileSystemRepresentation;
        struct stat st;
        if (lstat(cpath, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != 0) {
            os_log_error(_SVSyncLog, "filter absent or unsafe; refusing update");
            SVDiagLog(@"filter unsafe path=%@ errno=%d", filterPath, errno);
            return;
        }

        NSDictionary *payload = @{@"Filter": @{@"Bundles": sorted}};
        NSDictionary *existing = [NSDictionary dictionaryWithContentsOfFile:filterPath];
        if ([existing isEqual:payload]) {
            if (![_SVLastBundles isEqual:sorted]) {
                os_log(_SVSyncLog, "injection filter synchronized bundles=%{public}@", sorted);
                _SVLastBundles = sorted;
            }
            if (!_SVSyncLastLogged) {
                _SVSyncLastLogged = YES;
                SVDiagLog(@"filter already in sync bundles=%@", sorted);
            }
            return;  // 内容未变：不写盘
        }

        NSError *err = nil;
        NSData *data = [NSPropertyListSerialization
            dataWithPropertyList:payload format:NSPropertyListXMLFormat_v1_0 options:0 error:&err];
        if (!data) {
            os_log_error(_SVSyncLog, "filter serialization failed %{public}@", err);
            return;
        }

        // 原子替换：open(O_WRONLY|O_CREAT|O_EXCL) → write → fsync → close → rename → 回读校验
        NSString *tmpPath = [filterPath stringByAppendingFormat:@".sync.%u", getpid()];
        int fd = open(tmpPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0644);
        BOOL ok = YES;
        if (fd < 0) {
            os_log_error(_SVSyncLog, "filter temporary open failed errno=%d uid=%u",
                         errno, geteuid());
            return;
        }
        const char *bytes = data.bytes;
        size_t remaining = data.length;
        while (remaining > 0) {
            ssize_t n = write(fd, bytes, remaining);
            if (n < 0) {
                if (errno != EINTR) { ok = NO; break; }
                continue;
            }
            bytes += n;
            remaining -= n;
        }
        if (ok && fsync(fd) != 0) ok = NO;
        if (close(fd) != 0) ok = NO;
        if (ok && rename(tmpPath.fileSystemRepresentation, cpath) != 0) ok = NO;
        if (!ok) {
            int saved = errno;
            unlink(tmpPath.fileSystemRepresentation);
            os_log_error(_SVSyncLog, "filter atomic replace failed errno=%d", saved);
            return;
        }
        if (![[NSDictionary dictionaryWithContentsOfFile:filterPath] isEqual:payload]) {
            os_log_error(_SVSyncLog, "filter verification failed");
            return;
        }
        _SVLastBundles = sorted;
        SVDiagLog(@"filter updated bundles=%@", sorted);
        os_log(_SVSyncLog, "injection filter updated bundles=%{public}@; app restart required",
               sorted);
    }
}

// entry @0x4000 — root 门禁 → 串行队列 + /changed 触发 + 2s 兜底 timer → dispatch_main
int main(int argc, char *argv[]) {
    @autoreleasepool {
        _SVSyncLog = os_log_create("com.xx.supervolume", "injection-sync");
        SVDiagSetTag(@"daemon");
        if (geteuid() != 0) {
            os_log_error(_SVSyncLog, "root service required");
            return 0x4d;
        }
        dispatch_queue_t queue =
            dispatch_queue_create("com.xx.supervolume.injection-sync", DISPATCH_QUEUE_SERIAL);
        int token = 0;
        notify_register_dispatch("com.xx.superVolume/changed", &token, queue, ^(int t) {
            SVSyncFilter();
        });
        dispatch_source_t timer =
            dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(timer, 0, 2 * NSEC_PER_SEC, 250 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{ SVSyncFilter(); });
        dispatch_resume(timer);
        os_log(_SVSyncLog, "injection sync service started");
        SVDiagLog(@"daemon started root=%@ filter=%@", ApelinBootstrapRoot(), SVSyncFilterPath());
        dispatch_main();
    }
    return 0;
}
