// SVDiag.m — 常驻诊断日志实现（说明见 SVDiag.h；发版瘦身：删调试打点、保语义事件）
// 三个 Mach-O 各自编入一份（独立二进制，无共享符号）。只走 POSIX：fprintf/fopen，
// 不依赖 NSLog（设备无终端读不到）。
#import "SVDiag.h"
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>
#import <unistd.h>
#import <sys/stat.h>
#import <dispatch/dispatch.h>

static dispatch_queue_t SVDiagQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("com.chenlin8023.supervolume.re.diag", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static NSString *_SVDiagTag = @"?";
static NSString *_SVDiagPath;
static BOOL _SVDiagFileOn = YES;

void SVDiagSetTag(NSString *tag) { _SVDiagTag = [tag copy] ?: @"?"; }
NSString *SVDiagActivePath(void) { return _SVDiagPath; }
// 沙盒应用进程关掉文件落盘：共享目录写不进，兜底路径会把日志文件丢进应用自己的
// 容器（Documents/tmp）。应用进程的自证只走 SVDiagRelay 中继。
void SVDiagSetFileLogging(BOOL on) { _SVDiagFileOn = on; }

// 候选目录：主目录 → 进程 home/Documents → 进程临时目录
static NSArray *SVDiagCandidates(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    return @[
        [SVDIAG_DIR stringByAppendingPathComponent:SVDIAG_FILE],
        [docs stringByAppendingPathComponent:@"SuperVolumeRe-diag.log"],
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"SuperVolumeRe-diag.log"],
    ];
}

static void SVDiagWrite(NSString *line) {
    static off_t written = 0;
    BOOL root = (geteuid() == 0);
    if (root) {
        // 守护进程（root）先到时把目录让给 mobile，否则 SpringBoard/面板（mobile）写不进
        mkdir(SVDIAG_DIR.fileSystemRepresentation, 0777);
        chmod(SVDIAG_DIR.fileSystemRepresentation, 0777);
        chown(SVDIAG_DIR.fileSystemRepresentation, 501, 501);
    }
    for (NSString *path in SVDiagCandidates()) {
        if (written > SVDIAG_MAX && _SVDiagPath && [path isEqual:_SVDiagPath]) {
            unlink(path.fileSystemRepresentation);  // 超限整文件重来
            written = 0;
        }
        FILE *f = fopen(path.fileSystemRepresentation, "a");
        if (!f) continue;
        fseeko(f, 0, SEEK_END);
        written = ftello(f) + (off_t)line.length;
        fwrite(line.UTF8String, 1, line.length, f);
        fputc('\n', f);
        fclose(f);
        if (root) {  // Filza 是 root 读，这里只是别留下 mobile 改不了的 root 文件
            chmod(path.fileSystemRepresentation, 0666);
            chown(path.fileSystemRepresentation, 501, 501);
        }
        _SVDiagPath = path;
        return;
    }
    _SVDiagPath = nil;
}

void SVDiagLog(NSString *fmt, ...) {
    if (!_SVDiagFileOn) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *tag = _SVDiagTag;
    // 同步落盘（调试量很小）：进程随后崩溃也不丢最后几行
    void (^blk)(void) = ^{
        time_t now = time(NULL);
        struct tm tmv;
        localtime_r(&now, &tmv);
        char stamp[32];
        strftime(stamp, sizeof(stamp), "%m-%d %H:%M:%S", &tmv);
        SVDiagWrite([NSString stringWithFormat:@"[%s] [%@ pid=%d] %@", stamp, tag, getpid(), msg]);
    };
    if (dispatch_queue_get_label(NULL) && strcmp(dispatch_queue_get_label(NULL),
                                                dispatch_queue_get_label(SVDiagQueue())) == 0) {
        blk();
    } else {
        dispatch_sync(SVDiagQueue(), blk);
    }
}

#pragma mark - 应用进程 → SpringBoard 中继

// 每个事件一个独立 notify 名（<relay>.<event>）：Darwin state 是单槽，
// 共用一名时相邻事件的 set/post 会互相覆盖，SpringBoard 读到的是后发事件的值
// （首轮实测 TICK 行全被 TICK2 盖掉）。分开名字后各读各的槽，竞态消失。
void SVDiagRelay(uint32_t event, uint32_t a, uint32_t b) {
    static int tokens[128];
    static BOOL tried[128];
    static uint32_t counts[128];
    if (event == 0 || event >= 128) return;
    uint32_t n = counts[event]++;
    if (n >= 6 && n % 64 != 0) return;  // 防刷屏：同一事件前 6 次必发，之后每 64 次一次
    if (!tried[event]) {
        tried[event] = YES;
        NSString *name = [NSString stringWithFormat:@"%@.%u", SVDIAG_RELAY_NAME, event];
        if (notify_register_check(name.UTF8String, &tokens[event]) != 0) tokens[event] = -1;
    }
    if (tokens[event] < 0) return;
    uint64_t state = 0x8000000000000000ULL | ((uint64_t)(event & 0x7F) << 49)
                   | ((uint64_t)(b & 0xFFFF) << 33) | ((uint64_t)(a & 0xFFFF) << 17)
                   | ((uint64_t)getpid() & 0x1FFFF);
    notify_set_state(tokens[event], (int64_t)state);
    notify_post([[NSString stringWithFormat:@"%@.%u", SVDIAG_RELAY_NAME, event] UTF8String]);
}

void SVDiagRelayLog(uint64_t state, NSString *bundle) {
    // 按事件号定下标；7/8（原 TICK/TICK2）已摘除，占位符保持对齐
    static NSString *const names[] = {
        @"?", @"LOAD", @"STATE", @"QUEUE", @"PCM_CB", @"PCM_BIND", @"?", @"?", @"?",
        @"PLAYER", @"SESSION", @"POLICY", @"REPAIR", @"FG", @"STARTUP", @"LIFECYCLE",
    };
    uint32_t pid = state & 0x1FFFF;
    uint32_t a = (state >> 17) & 0xFFFF;
    uint32_t b = (state >> 33) & 0xFFFF;
    uint32_t event = (state >> 49) & 0x7F;
    NSString *name = event < 16 ? names[event] : [NSString stringWithFormat:@"EV%u", event];
    SVDiagLog(@"relay %@ [%@] a=%u b=%u (0x%04x 0x%04x)", name, bundle ?: @"?", a, b, a, b);
}
