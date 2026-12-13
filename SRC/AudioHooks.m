// AudioHooks.m — app 进程音频引擎（完整复原）
// 真值：decompiled/SuperVolume.arm64.c
//   _SVReadStateFrom @0x14018 / _SVRefreshMixState @0x14d90 / _SVRepairMix @0x14e30
//   _SVInstallOutputHooks @0x13240 / _SVOutputGain @0x190c8 / AudioQueue 族 @0x191e4-0x196d4
//   RemoteIO PCM 族 @0x197ac-0x1b3a0 / _SVRestoreAll @0x1b44c / _SVApply @0x1b7ec
//   helpers @0x1ba7c-0x1ce70 / 生命周期块 @0x12a6c-0x16ac4 / 启动胶囊 @0x15650
//
// 机制速记：
//   · 音量实现 = 两层：AVPlayer/AVAudioPlayer 直接改 setVolume:（base×gain）；
//     AudioQueue 改 SetParameter；RemoteIO (ouic) 走 render callback/notify 逐样本缩放
//   · _SVActive = 该 app 的 mix 接管位（state bit62，HUD 按 app 的 mix 偏好下发）
//   · 接管关 → _SVRestoreAll 恢复 base；接管开 → 全量重灌 base×gain
//   · 汽水音乐(com.soda.music) _SVForcePCM=1：强制 PCM 线，跳过 setVolume 改写
//   · 被 MSHookFunction 挂掉的 C 函数只能经原函数指针调用（_SVQueueSet 等），
//     函数体内直接调函数名 = 无限递归（栈溢出闪退）
//   · PCM 槽位两个标志：+0x24 notifySkip（缩放让位给 notify 路径）/ +0x25 bindSlot
//     （bindOutput 槽，格式读 Output scope）；回调槽与 notify 槽同 unit 时只留 notify 一路，
//     否则 gain 被乘两次

#import "SuperVolume.h"
#import "AudioHooks.h"
#import "SVHUD.h"
#import "SVDiag.h"
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <notify.h>
#import <dlfcn.h>
#import <pthread.h>
#import <math.h>
#import <objc/runtime.h>
#import <objc/message.h>

#pragma mark - 全局状态（_SV* 符号，地址为 dylib 内 BSS 位点）

os_log_t _SVLog;
NSString *_SVBundle;
BOOL _SVForcePCM;                 // com.soda.music 专用
static BOOL _SVPreferPCM;                // RemoteIO 最终输出绑定成功后置 1
static BOOL _SVManagedPlayerSeen;        // 见过 AVPlayer/AVAudioPlayer/Renderer
static volatile BOOL _SVActive;          // state bit62（本 app 是否被插件接管）
static BOOL _SVMix;                      // _SVActive && 总开关（bit62 && bit16）
static volatile float _SVAppGain;        // state 低 16 位 /10000
static NSHashTable *_SVPlayers;          // AVPlayer/AVAudioPlayer 弱引用表
static NSHashTable *_SVRenderers;        // AVSampleBufferAudioRenderer 弱引用表
static int _SVToken = -1;                // <bundle> 主通道 token
static int _SVRunningToken = -1, _SVForegroundToken = -1, _SVDefaultToken = -1;
static dispatch_source_t _SVBindingTimer;
static volatile long _SVRendererBuffers, _SVOutputStops, _SVPCMTotalRendered;
static unsigned long long _SVLastState = 0xFFFFFFFFFFFFFFFFULL;   // bindingTimer 变更检测（原版初值 -1）
static long _SVBackgroundProbeGeneration;   // 后台探针代号（原符号 _SVChanged_block_invoke_2_generation）

// 关联对象键
static char _SVBaseKey;                  // player 原始 base volume
static char _SVRendererBaseKey;
static char _SVBackgroundPolicyKey;

// AudioQueue 表（64 槽）
static pthread_mutex_t _SVOutputLock = PTHREAD_MUTEX_INITIALIZER;
static void *_SVQueues[64];
static float _SVQueueBase[64];

// RemoteIO PCM 上下文表（256 槽 × 0x50 字节，字段偏移与原版一致）
typedef struct SVPCMContext {
    AudioUnit unit;                      // +0x00
    AURenderCallback origCB;             // +0x08  原回调（bindOutput 槽为 NULL）
    void *refcon;                        // +0x10  原回调 refCon
    int formatType;                      // +0x18  0=不支持 1=float32 2=int16
    UInt32 channels;                     // +0x1C
    UInt32 interleaved;                  // +0x20  非交错位取反
    uint8_t notifySkip;                  // +0x24  render 回调路径跳过缩放（notify 已接管）
    uint8_t bindSlot;                    // +0x25  bindOutput 槽标记（格式读 Output scope）
    uint8_t reserved26[2];
    long renderCount;                    // +0x28
    float peakIn, peakOut;               // +0x30 / +0x34
    char diagLatched;                    // +0x38  一次性诊断锁存
    float diagGain;                      // +0x3C
    float diagPeakIn;                    // +0x40
    float diagPeakOut;                   // +0x44
    long diagCount;                      // +0x48
} SVPCMContext;
_Static_assert(sizeof(SVPCMContext) == 0x50, "SVPCMContext 尺寸必须与原版一致");
static pthread_mutex_t _SVPCMLock = PTHREAD_MUTEX_INITIALIZER;
static SVPCMContext _SVPCMContexts[256];
static int _SVPCMCount;
static volatile long _SVDiagnosticGeneration;

// 原 C 函数指针（MSHookFunction 回填）
typedef OSStatus (*SVQueueNewOutputFn)(const AudioStreamBasicDescription *, UInt32, void *,
                                       AudioQueueOutputCallback, CFRunLoopRef, CFStringRef,
                                       UInt32, AudioQueueRef *);
static SVQueueNewOutputFn _SVQueueNewOutput;
static OSStatus (*_SVQueueSet)(AudioQueueRef, AudioQueueParameterID, AudioQueueParameterValue);
static OSStatus (*_SVQueueStart)(AudioQueueRef, CFRunLoopRef, CFStringRef);
static OSStatus (*_SVQueueDispose)(AudioQueueRef, Boolean);
static OSStatus (*_SVUnitProperty)(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, void *, UInt32);
static OSStatus (*_SVUnitInitialize)(AudioUnit);
static OSStatus (*_SVOutputStart)(AudioUnit);
static OSStatus (*_SVOutputStopOriginal)(AudioUnit);
static OSStatus (*_SVPCMDisposeOriginal)(AudioComponentInstance);
static OSStatus (*_SVUnitAddRenderNotify)(AudioUnit, AURenderCallback, void *);
static OSStatus (*_SVUnitRemoveRenderNotify)(AudioUnit, AURenderCallback, void *);

// ObjC 原实现指针（MSHookMessageEx 回填）
static void (*_SVPlayerVolume)(AVPlayer *, SEL, float);
static void (*_SVRate)(AVPlayer *, SEL, float);
static void (*_SVBackgroundPolicyOriginal)(AVPlayer *, SEL, long);
static void (*_SVPlayerPlayOriginal)(AVPlayer *, SEL);
static void (*_SVPlayerPauseOriginal)(AVPlayer *, SEL);
static void (*_SVRendererVolumeOriginal)(id, SEL, float);
static void (*_SVRendererEnqueueOriginal)(id, SEL, CMSampleBufferRef);
static void (*_SVAudioVolume)(AVAudioPlayer *, SEL, float);
static void (*_SVAudioFade)(AVAudioPlayer *, SEL, float, NSTimeInterval);
static BOOL (*_SVPlay)(AVAudioPlayer *, SEL);
static BOOL (*_SVTimedPlay)(AVAudioPlayer *, SEL, NSTimeInterval);
static BOOL (*_SVCategory)(AVAudioSession *, SEL, NSString *, NSUInteger, NSError **);
static BOOL (*_SVModeCategory)(AVAudioSession *, SEL, NSString *, NSString *, NSUInteger, NSError **);
static BOOL (*_SVSimpleCategory)(AVAudioSession *, SEL, NSString *, NSError **);
static BOOL (*_SVPolicyCategory)(AVAudioSession *, SEL, NSString *, NSString *,
                                 AVAudioSessionRouteSharingPolicy, AVAudioSessionCategoryOptions,
                                 NSError **);
static BOOL (*_SVActiveOriginal)(AVAudioSession *, SEL, BOOL, NSError **);
static BOOL (*_SVActiveOptionsOriginal)(AVAudioSession *, SEL, BOOL, NSUInteger, NSError **);

#pragma mark - 前置声明

static float _SVClamp(float v);
static BOOL _SVBackgroundEligible(void);
static void _SVApplyBackgroundPolicy(AVPlayer *player);
static void _SVApply(id player);
static void _SVApplyRenderer(id renderer);
static void _SVApplyOutputs(void);
static void _SVRestoreAll(void);
static void _SVRefreshMixState(void);
static void _SVRepairMix(AVAudioSession *session);
static void _SVReadStateFrom(int token);
static void _SVReadState(void);
static void _SVTraceOutput(void);
static void _SVPCMDiagnostics(void);
static void _SVOutputStrategyChanged(void);
static void _SVShowStartupHUD(void);
static int _SVInstallOutputHooks(void);

// 调试期自证（应用进程 → SpringBoard 日志的中继；排障收尾后整段移除）
#define SVDBG(ev, a, b) SVDiagRelay(SVD_EV_##ev, (uint32_t)(a), (uint32_t)(b))
static uint32_t _SVQ16(float v) { return (uint32_t)lroundf(_SVClamp(v) * 65535.0f); }

#pragma mark - 基础 helper

// @0xdf24（SVHUD.m 同源；此处 static 副本）
static float _SVClamp(float v) {
    if (isinf(v)) return 1.0f;
    return MIN(1.0f, MAX(0.0f, v));
}

// @0x190c8 — 输出增益：接管中用 AppGain，否则 1.0
static float _SVOutputGain(void) { return _SVActive ? _SVAppGain : 1.0f; }

// @0x1a160 — AudioQueue 增益：ForcePCM 时不动队列音量
static float _SVQueueGain(void) { return _SVForcePCM ? 1.0f : _SVOutputGain(); }

// @0x1c13c — 首次见到 player：记 base=当前 volume，入弱表
static void _SVTrack(id player) {
    _SVManagedPlayerSeen = YES;
    @synchronized (_SVPlayers) {
        if (objc_getAssociatedObject(player, &_SVBaseKey) == nil) {
            float v = _SVClamp([(AVPlayer *)player volume]);
            objc_setAssociatedObject(player, &_SVBaseKey, @(v), OBJC_ASSOCIATION_RETAIN);
        }
        [_SVPlayers addObject:player];
    }
}

// @0x1cd64
static void _SVRemember(float base, id player) {
    _SVTrack(player);
    objc_setAssociatedObject(player, &_SVBaseKey, @( _SVClamp(base) ),
                             OBJC_ASSOCIATION_RETAIN);
}

// @0x1c32c
static float _SVRendererBase(id renderer) {
    NSNumber *n = objc_getAssociatedObject(renderer, &_SVRendererBaseKey);
    return n ? _SVClamp(n.floatValue) : 1.0f;
}

// @0x1bffc — active && mix && category==Playback
static BOOL _SVBackgroundEligible(void) {
    if (_SVActive && _SVMix)
        return [AVAudioSession.sharedInstance.category
                isEqualToString:AVAudioSessionCategoryPlayback];
    return NO;
}

// @0x1be60 — 后台播放策略：eligible 时存原值并强制 3（continuePlaying）
static void _SVApplyBackgroundPolicy(AVPlayer *player) {
    if (!_SVBackgroundPolicyOriginal) return;
    id saved = objc_getAssociatedObject(player, &_SVBackgroundPolicyKey);
    if (_SVBackgroundEligible()) {
        if (!saved) {
            id cur = nil;
            @try { cur = [player valueForKey:@"audiovisualBackgroundPlaybackPolicy"]; }
            @catch (NSException *e) { cur = @0; }
            objc_setAssociatedObject(player, &_SVBackgroundPolicyKey, cur ?: @0,
                                     OBJC_ASSOCIATION_RETAIN);
        }
        _SVBackgroundPolicyOriginal(player, @selector(setAudiovisualBackgroundPlaybackPolicy:), 3);
    } else if (saved) {
        _SVBackgroundPolicyOriginal(player, @selector(setAudiovisualBackgroundPlaybackPolicy:),
                                    [saved integerValue]);
        objc_setAssociatedObject(player, &_SVBackgroundPolicyKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// @0x1c938 — Playback + (Default/MoviePlayback/SpokenAudio) 才允许强改 mix
static BOOL _SVPlaybackMixEligible(NSString *category, NSString *mode) {
    if (![category isEqualToString:AVAudioSessionCategoryPlayback]) return NO;
    return [mode isEqualToString:AVAudioSessionModeDefault]
        || [mode isEqualToString:AVAudioSessionModeMoviePlayback]
        || [mode isEqualToString:AVAudioSessionModeSpokenAudio];
}

// @0x1ca4c — mix 开且 eligible：options 清 0x13（DuckOthers 0x2 / InterruptSpokenAudio 0x10
// / bit0 位）后置 MixWithOthers(0x1)
static AVAudioSessionCategoryOptions _SVOptions(NSString *category, NSString *mode,
                                                AVAudioSessionCategoryOptions options) {
    if (_SVMix && _SVPlaybackMixEligible(category, mode))
        return (AVAudioSessionCategoryOptions)((options & 0xFFFFFFFFFFFFFFECULL) | 1);
    return options;
}

// @0x1b7ec — 对单个 player 重灌 base×gain（ForcePCM=汽水线例外：应用自己镜像音量）
// 【偏离原版】原版 preferPCM 时不再缩放播放器——PCM 管线放开后两条线样本级不重叠，
// 同时缩放不叠加，此处不再让位。
static void _SVApply(id player) {
    _SVTrack(player);
    NSNumber *base = objc_getAssociatedObject(player, &_SVBaseKey);
    if (!base) return;
    float b = base.floatValue;
    float factor = _SVForcePCM ? 1.0f : _SVAppGain;
    float out = b * factor;
    if ([player isKindOfClass:[AVPlayer class]]) {
        _SVApplyBackgroundPolicy(player);
        _SVPlayerVolume(player, @selector(setVolume:), out);
    } else if ([player isKindOfClass:[AVAudioPlayer class]]) {
        _SVAudioVolume(player, @selector(setVolume:), out);
    }
    os_log(_SVLog, "apply app=%{public}@ base=%.3f gain=%.3f output=%.3f",
           _SVBundle, b, _SVAppGain, out);
}

// @0x1ba7c
static void _SVApplyRenderer(id renderer) {
    if (_SVRendererVolumeOriginal)
        _SVRendererVolumeOriginal(renderer, @selector(setVolume:),
                                  _SVRendererBase(renderer) * (_SVActive ? _SVAppGain : 1.0f));
}

// @0x1bb58 — 全队列重灌（经原函数指针，绕开自身的 AudioQueueSetParameter 钩子）
static void _SVApplyOutputs(void) {
    pthread_mutex_lock(&_SVOutputLock);
    for (int i = 0; i < 64; i++) {
        if (_SVQueues[i])
            _SVQueueSet(_SVQueues[i], kAudioQueueParam_Volume,
                        _SVQueueBase[i] * _SVQueueGain());
    }
    pthread_mutex_unlock(&_SVOutputLock);
}

// @0x1b44c — mix 接管解除：全部 player 恢复 base 并清表
static void _SVRestoreAll(void) {
    NSArray *all;
    @synchronized (_SVPlayers) {
        all = [_SVPlayers allObjects];
        [_SVPlayers removeAllObjects];
    }
    for (id player in all) {
        if ([player isKindOfClass:[AVPlayer class]]) _SVApplyBackgroundPolicy(player);
        NSNumber *base = objc_getAssociatedObject(player, &_SVBaseKey);
        if (base) {
            SEL setVol = @selector(setVolume:);
            if ([player isKindOfClass:[AVPlayer class]])
                _SVPlayerVolume(player, setVol, base.floatValue);
            else if ([player isKindOfClass:[AVAudioPlayer class]])
                _SVAudioVolume(player, setVol, base.floatValue);
            objc_setAssociatedObject(player, &_SVBaseKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

// @0x14d90 — 从主通道 state 重读 mix 位（总开关/mix 任一变化都会经过这里）
static void _SVRefreshMixState(void) {
    unsigned long long state = 0;
    if (_SVToken >= 0 && notify_get_state(_SVToken, &state) == 0 && (state >> 63) & 1)
        _SVMix = ((state >> 62) & 1) && (state & 0x10000);
}

// @0x14e30 — 修 session mix：线程内重入哨兵 + category/mode 合法才改；仅当 options 会变或
// routeSharingPolicy 非 Default 时经原函数指针下发（绕开自身钩子）
static __thread BOOL _SVMixRepairing;
static void _SVRepairMix(AVAudioSession *session) {
    if (!_SVMix || _SVMixRepairing || !_SVPolicyCategory) return;
    _SVMixRepairing = YES;
    NSString *category = session.category;
    NSString *mode = session.mode;
    if (_SVPlaybackMixEligible(category, mode)) {
        AVAudioSessionCategoryOptions cur = session.categoryOptions;
        AVAudioSessionCategoryOptions want = _SVOptions(category, mode, cur);
        if (cur != want || session.routeSharingPolicy != AVAudioSessionRouteSharingPolicyDefault) {
            NSError *err = nil;
            BOOL ok = _SVPolicyCategory(session,
                @selector(setCategory:mode:routeSharingPolicy:options:error:),
                category, mode, (AVAudioSessionRouteSharingPolicy)0, want, &err);
            os_log(_SVLog, "mix repair ok=%d options=%lu error=%ld", ok,
                   (unsigned long)want, (long)err.code);
            SVDBG(REPAIR, 1 | (ok << 2), err.code);
        } else {
            SVDBG(REPAIR, 1, 0);
        }
    } else {
        SVDBG(REPAIR, 0, 0);
    }
    _SVMixRepairing = NO;
}

// @0x1ce70
static void _SVLogSession(AVAudioSession *session, BOOL active, BOOL ok) {
    os_log(_SVLog, "session active=%d ok=%d mix=%d category=%{public}@ mode=%{public}@ "
           "options=%lu policy=%lu other=%d",
           active, ok, _SVMix, session.category, session.mode,
           (unsigned long)session.categoryOptions,
           (unsigned long)session.routeSharingPolicy, session.isOtherAudioPlaying);
}

// @0x14018 — 状态机心脏：marker 校验 → gain/mix/active 三元组 → 全量应用/恢复
static void _SVReadStateFrom(int token) {
    unsigned long long state = 0;
    if (token < 0 || notify_get_state(token, &state) != 0 || !((state >> 63) & 1)) return;
    BOOL mix = (state >> 62) & 1;
    _SVAppGain = _SVClamp((float)(uint16_t)state / 10000.0f);
    BOOL wasActive = _SVActive;
    _SVActive = mix;
    BOOL enabled = (state & 0x10000) != 0;
    _SVMix = mix && enabled;
    if (!mix) {
        if (wasActive) _SVRestoreAll();   // 仅在「接管 → 解除」的那一次恢复原始音量
    } else {
        for (id p in [_SVPlayers allObjects]) _SVApply(p);
        for (id r in [_SVRenderers allObjects]) _SVApplyRenderer(r);
    }
    if (!mix) {
        for (id r in [_SVRenderers allObjects]) _SVApplyRenderer(r);
    }
    _SVApplyOutputs();
    _SVTraceOutput();
    _SVPCMDiagnostics();
    if (mix && enabled) _SVRepairMix(AVAudioSession.sharedInstance);
    os_log(_SVLog, "state active=%d gain=%.3f mix=%d", _SVActive, _SVAppGain, enabled);
    SVDBG(STATE, 1 | (mix << 1) | (_SVMix << 2) | (enabled << 3) | (_SVPreferPCM << 4)
              | (_SVForcePCM << 5) | (_SVManagedPlayerSeen << 6)
              | ((token == _SVDefaultToken) << 7), _SVQ16(_SVAppGain));
    dispatch_async(dispatch_get_main_queue(), ^{ _SVShowStartupHUD(); });   // block 469 @0x1be38
}

static void _SVReadState(void) { _SVReadStateFrom(_SVToken); }

// @0x1bcf0 — 3 次 1s 延迟增益审计（防竞态后校验）
static void _SVTraceOutput(void) {
    long gen = ++_SVDiagnosticGeneration;
    for (int i = 1; i <= 3; i++) {
        dispatch_after(dispatch_time(0, i * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (gen == _SVDiagnosticGeneration) {
                os_log(_SVLog, "gain audit app=%{public}@ requested=%.4f system=%.4f "
                       "pcmStrategy=%d managed=%d",
                       _SVBundle, _SVAppGain, AVAudioSession.sharedInstance.outputVolume,
                       _SVPreferPCM, _SVManagedPlayerSeen);
                _SVPCMDiagnostics();
            }
        });
    }
}

// @0x12ee4 — PCM 一次性审计：每个槽首次渲染后报一次（含输入/输出峰值比）
static void _SVPCMDiagnostics(void) {
    pthread_mutex_lock(&_SVPCMLock);
    for (int i = 0; i < _SVPCMCount; i++) {
        SVPCMContext *ctx = &_SVPCMContexts[i];
        if (!ctx->renderCount || ctx->diagLatched) continue;
        ctx->diagLatched = 1;
        float ratio = ctx->diagPeakIn > 0 ? ctx->diagPeakOut / ctx->diagPeakIn : 0.0f;
        os_log(_SVLog, "PCM audit unit=%p final=%d block=%lu requested=%.4f applied=%.4f "
               "input=%.6f output=%.6f ratio=%.4f",
               ctx->unit, ctx->bindSlot, (unsigned long)ctx->diagCount, _SVOutputGain(),
               ctx->diagGain, ctx->diagPeakIn, ctx->diagPeakOut, ratio);
    }
    pthread_mutex_unlock(&_SVPCMLock);
}

#pragma mark - AVPlayer / AVAudioPlayer / Renderer hook 替身

// @0x16bb0 — setVolume: 改写为 base×gain（ForcePCM=汽水线例外）
static void _SVSetPlayer(float volume, AVPlayer *self, SEL _cmd) {
    _SVTrack(self);
    _SVApplyBackgroundPolicy(self);
    _SVRemember(volume, self);
    float out = volume;
    if (_SVActive && !_SVForcePCM)
        out = _SVClamp(volume) * _SVAppGain;
    _SVPlayerVolume(self, _cmd, out);
    SVDBG(PLAYER, 1 | (_SVPreferPCM << 4), _SVQ16(volume));
}

// @0x16cb8 — setRate:（0=暂停请求，留日志）
static void _SVSetRate(float rate, AVPlayer *self, SEL _cmd) {
    _SVTrack(self);
    if (_SVActive) _SVApply(self);
    if (rate == 0.0f) os_log(_SVLog, "player requested pause app=%{public}@", _SVBundle);
    _SVRate(self, _cmd, rate);
}

// @0x16e20 — 后台策略 hook：eligible 存原值并强制 3，否则清存值透传
static void _SVSetBackgroundPolicy(id self, SEL _cmd, long policy) {
    long out = policy;
    if (_SVBackgroundEligible()) {
        objc_setAssociatedObject(self, &_SVBackgroundPolicyKey, @(policy),
                                 OBJC_ASSOCIATION_RETAIN);
        out = 3;
    } else {
        objc_setAssociatedObject(self, &_SVBackgroundPolicyKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    _SVBackgroundPolicyOriginal(self, _cmd, out);
}

// @0x16f10 / @0x16fa4
static void _SVPlayerPlay(AVPlayer *self, SEL _cmd) {
    _SVTrack(self);
    if (_SVActive) _SVApply(self);
    _SVPlayerPlayOriginal(self, _cmd);
}
static void _SVPlayerPause(AVPlayer *self, SEL _cmd) {
    os_log(_SVLog, "AVPlayer pause requested app=%{public}@", _SVBundle);
    _SVPlayerPauseOriginal(self, _cmd);
}

// @0x1725c — renderer 音量：base 记账 + ×gain（首 24 次留日志）
static void _SVSetRendererVolume(float volume, id self, SEL _cmd) {
    _SVManagedPlayerSeen = YES;
    float base = _SVClamp(volume);
    objc_setAssociatedObject(self, &_SVRendererBaseKey, @(base), OBJC_ASSOCIATION_RETAIN);
    @synchronized (_SVRenderers) { [_SVRenderers addObject:self]; }
    float factor = _SVActive ? _SVAppGain : 1.0f;
    _SVRendererVolumeOriginal(self, _cmd, base * factor);
    static long reports = 0;
    long n = reports;
    if (n < 24)
        os_log(_SVLog, "sample-buffer renderer volume base=%.3f gain=%.3f output=%.3f active=%d",
               base, factor, base * factor, _SVActive);
    reports = n + 1;
    SVDBG(PLAYER, 3 | (_SVPreferPCM << 4), _SVQ16(base));
}

// @0x1756c — enqueue 首次见 renderer 补记账并应用；计数审计（1、每 500 次）
static void _SVEnqueueRenderer(id self, SEL _cmd, CMSampleBufferRef buf) {
    _SVManagedPlayerSeen = YES;
    BOOL first = NO;
    @synchronized (_SVRenderers) {
        if (![_SVRenderers containsObject:self]) {
            [_SVRenderers addObject:self];
            first = YES;
        }
    }
    if (first) {
        if (!objc_getAssociatedObject(self, &_SVRendererBaseKey))
            objc_setAssociatedObject(self, &_SVRendererBaseKey, @1.0f, OBJC_ASSOCIATION_RETAIN);
        _SVApplyRenderer(self);
    }
    long n = ++_SVRendererBuffers;
    if (n == 1 || n % 500 == 0)
        os_log(_SVLog, "sample-buffer renderer enqueue count=%lu active=%d gain=%.3f",
               (unsigned long)n, _SVActive, _SVAppGain);
    _SVRendererEnqueueOriginal(self, _cmd, buf);
}

// @0x1789c / @0x17994 — AVAudioPlayer 音量/淡入淡出改写（ForcePCM=汽水线例外）
static void _SVSetAudio(float volume, AVAudioPlayer *self, SEL _cmd) {
    _SVRemember(volume, self);
    float out = volume;
    if (_SVActive && !_SVForcePCM)
        out = _SVClamp(volume) * _SVAppGain;
    _SVAudioVolume(self, _cmd, out);
    SVDBG(PLAYER, 2 | (_SVPreferPCM << 4), _SVQ16(volume));
}
static void _SVFade(float volume, id self, SEL _cmd, NSTimeInterval duration) {
    _SVRemember(volume, self);
    float out = volume;
    if (_SVActive && !_SVForcePCM)
        out = _SVClamp(volume) * _SVAppGain;
    _SVAudioFade(self, _cmd, out, duration);
}

// @0x17a9c / @0x17b38
static BOOL _SVStart(AVAudioPlayer *self, SEL _cmd) {
    _SVTrack(self);
    if (_SVActive) _SVApply(self);
    return _SVPlay(self, _cmd);
}
static BOOL _SVStartTimed(AVAudioPlayer *self, SEL _cmd, NSTimeInterval t) {
    _SVTrack(self);
    if (_SVActive) _SVApply(self);
    return _SVTimedPlay(self, _cmd, t);
}

// @0x17be4 / @0x17cfc / @0x17e1c / @0x17f88 — 四变体 setCategory：统一过 _SVOptions
// （options 为 NSUInteger 位掩码、routeSharingPolicy 为整数枚举——都不是对象）
static BOOL _SVSetCategory(AVAudioSession *self, SEL _cmd, NSString *cat,
                           NSUInteger opts, NSError **err) {
    NSUInteger o = _SVOptions(cat, self.mode, opts);
    SVDBG(POLICY, 1 | (_SVMix << 4) | (_SVPlaybackMixEligible(cat, self.mode) << 5)
                  | ((o != opts) << 6), o);
    return _SVCategory(self, _cmd, cat, o, err);
}
static BOOL _SVSetModeCategory(AVAudioSession *self, SEL _cmd, NSString *cat, NSString *mode,
                               NSUInteger opts, NSError **err) {
    NSUInteger o = _SVOptions(cat, mode, opts);
    SVDBG(POLICY, 2 | (_SVMix << 4) | (_SVPlaybackMixEligible(cat, mode) << 5)
                  | ((o != opts) << 6), o);
    return _SVModeCategory(self, _cmd, cat, mode, o, err);
}
static BOOL _SVSetSimpleCategory(AVAudioSession *self, SEL _cmd, NSString *cat, NSError **err) {
    if (!_SVMix || ![cat isEqualToString:AVAudioSessionCategoryPlayback])
        return _SVSimpleCategory(self, _cmd, cat, err);
    // objc_msgSend 走 setCategory:withOptions:error:（会再过一次 _SVSetCategory，结果等价）
    return [self setCategory:cat withOptions:_SVOptions(cat, self.mode, 0) error:err];
}
static BOOL _SVSetPolicyCategory(AVAudioSession *self, SEL _cmd, NSString *cat, NSString *mode,
                                 AVAudioSessionRouteSharingPolicy policy, NSUInteger opts,
                                 NSError **err) {
    AVAudioSessionRouteSharingPolicy p = policy;
    NSUInteger o = opts;
    if (_SVMix && _SVPlaybackMixEligible(cat, mode)) p = (AVAudioSessionRouteSharingPolicy)0;
    if (p == 0) o = _SVOptions(cat, mode, opts);
    SVDBG(POLICY, 4 | (_SVMix << 4) | (_SVPlaybackMixEligible(cat, mode) << 5)
                  | ((p != policy || o != opts) << 6), o);
    return _SVPolicyCategory(self, _cmd, cat, mode, p, o, err);
}

// @0x1810c / @0x181f4 — setActive：激活前刷新 mix 状态并修复，然后留审计日志
static BOOL _SVSetActive(AVAudioSession *self, SEL _cmd, BOOL active, NSError **err) {
    if (active) { _SVRefreshMixState(); _SVRepairMix(self); }
    BOOL ok = _SVActiveOriginal(self, _cmd, active, err);
    _SVLogSession(self, active, ok);
    SVDBG(SESSION, (active ? 1 : 0) | ((ok ? 1 : 0) << 1) | (_SVMix << 2)
                   | ((uint32_t)(self.routeSharingPolicy & 7) << 3), self.categoryOptions);
    return ok;
}
static BOOL _SVSetActiveOptions(AVAudioSession *self, SEL _cmd, BOOL active,
                                NSUInteger opts, NSError **err) {
    if (active) { _SVRefreshMixState(); _SVRepairMix(self); }
    BOOL ok = _SVActiveOptionsOriginal(self, _cmd, active, opts, err);
    _SVLogSession(self, active, ok);
    SVDBG(SESSION, (active ? 1 : 0) | ((ok ? 1 : 0) << 1) | (_SVMix << 2)
                   | ((uint32_t)(self.routeSharingPolicy & 7) << 3)
                   | (1 << 6), opts);
    return ok;
}

#pragma mark - AudioQueue 族

// @0x1a038 — 64 槽表：命中返回下标；未命中借空槽登记（base 读现值）
static int _SVFindQueue(AudioQueueRef q) {
    int free_ = -1;
    for (int i = 0; i < 64; i++) {
        if (_SVQueues[i] == q) return i;
        if (!_SVQueues[i] && free_ < 0) free_ = i;
    }
    if (free_ >= 0) {
        _SVQueues[free_] = q;
        _SVQueueBase[free_] = 1.0f;
        AudioQueueGetParameter(q, kAudioQueueParam_Volume, &_SVQueueBase[free_]);
    }
    return free_;
}

// @0x191e4 — AudioQueueNewOutput（真实 8 参数；反编译只见 7 个，少转发的那个正是
// 输出句柄指针）：创建成功后自动绑表并应用当前 gain
static OSStatus _SVQueueCreate(const AudioStreamBasicDescription *fmt, UInt32 bufferBytes,
                               void *userData, AudioQueueOutputCallback cb, CFRunLoopRef runLoop,
                               CFStringRef mode, UInt32 flags, AudioQueueRef *aq) {
    OSStatus st = _SVQueueNewOutput(fmt, bufferBytes, userData, cb, runLoop, mode, flags, aq);
    if (st == 0 && aq && *aq) {
        _SVPreferPCM = NO;
        pthread_mutex_lock(&_SVOutputLock);
        int i = _SVFindQueue(*aq);
        if (i >= 0) {
            float v = _SVQueueBase[i] * _SVQueueGain();
            _SVQueueSet(*aq, kAudioQueueParam_Volume, v);
            SVDBG(QUEUE, (uint32_t)(i + 1) | (1 << 8), _SVQ16(v));
        }
        pthread_mutex_unlock(&_SVOutputLock);
        os_log(_SVLog, "AudioQueue automatically bound gain=%.3f", _SVOutputGain());
    }
    return st;
}

// @0x19440 — AudioQueueSetParameter：只拦 kAudioQueueParam_Volume(1)，记 base 并下发 base×gain
static OSStatus _SVQueueVolume(AudioQueueRef q, AudioQueueParameterID param,
                               AudioQueueParameterValue value) {
    OSStatus st;
    if (param == 1) {
        pthread_mutex_lock(&_SVOutputLock);
        int i = _SVFindQueue(q);
        if (i >= 0) _SVQueueBase[i] = value;
        float v = value * _SVQueueGain();
        st = _SVQueueSet(q, param, v);
        SVDBG(QUEUE, (uint32_t)(i < 0 ? 0 : i + 1) | (2 << 8), _SVQ16(v));
        pthread_mutex_unlock(&_SVOutputLock);
        return st;
    }
    return _SVQueueSet(q, param, value);
}

// @0x19540 — AudioQueueStart：先重灌一次再放行
static OSStatus _SVQueueBegin(AudioQueueRef q, CFRunLoopRef runLoop, CFStringRef mode) {
    OSStatus applied = -50 /*paramErr*/;
    pthread_mutex_lock(&_SVOutputLock);
    int i = _SVFindQueue(q);
    if (i >= 0) {
        float v = _SVQueueBase[i] * _SVQueueGain();
        applied = _SVQueueSet(q, kAudioQueueParam_Volume, v);
        SVDBG(QUEUE, (uint32_t)(i + 1) | (3 << 8), _SVQ16(v));
    }
    pthread_mutex_unlock(&_SVOutputLock);
    os_log(_SVLog, "AudioQueue start gain=%.3f status=%d", _SVOutputGain(), applied);
    return _SVQueueStart(q, runLoop, mode);
}

// @0x196d4 — AudioQueueDispose：成功后清槽
static OSStatus _SVQueueClose(AudioQueueRef q, Boolean immediate) {
    OSStatus st = _SVQueueDispose(q, immediate);
    if (st == 0) {
        pthread_mutex_lock(&_SVOutputLock);
        for (int i = 0; i < 64; i++)
            if (_SVQueues[i] == q) {
                _SVQueues[i] = NULL;
                SVDBG(QUEUE, (uint32_t)(i + 1) | (4 << 8), 0);
            }
        pthread_mutex_unlock(&_SVOutputLock);
    }
    return st;
}

#pragma mark - RemoteIO PCM 族

// @0x1a398 — 读 StreamFormat：'lpcm' + 小端 + float32/int16 才接。
// 判定用的「声道变量」语义照原版：交错流 = mChannelsPerFrame（整缓冲逐样本缩放）、
// 非交错流 = 1（每个 buffer 本来就是单声道，逐 buffer 缩放）；字节判定用 mBytesPerFrame
// （交错立体声=8，非交错=4）。首轮转写把这条写反了 → 所有格式判死、PCM 缩放全灭
// （diag 实锤 PCM_CB b=0=formatType 0），2026-12-13 修正。
// 实际缩放时每 buffer 的声道数在 _SVPCMScaleBuffer 里按同一规则现算。
static void _SVPCMFormat(SVPCMContext *ctx) {
    AudioStreamBasicDescription asbd;
    memset(&asbd, 0, sizeof(asbd));
    UInt32 size = sizeof(asbd);
    OSStatus st = AudioUnitGetProperty(ctx->unit, kAudioUnitProperty_StreamFormat,
                                       ctx->bindSlot ? kAudioUnitScope_Output
                                                     : kAudioUnitScope_Input,
                                       0, &asbd, &size);
    BOOL ok = (st == 0 && asbd.mFormatID == 'lpcm' && !(asbd.mFormatFlags & 2));
    int type = 0;
    UInt32 interleaved = (asbd.mFormatFlags & 0x20) == 0;   // 0x20 = NonInterleaved 位
    UInt32 chVar = interleaved ? asbd.mChannelsPerFrame : 1;
    if (ok && chVar != 0 && chVar < 0x21) {
        if ((asbd.mFormatFlags & 1) && asbd.mBitsPerChannel == 32
            && asbd.mBytesPerFrame == chVar * 4)
            type = 1;                                  // float32
        else if (!(asbd.mFormatFlags & 1) && (asbd.mFormatFlags & 4)
                 && asbd.mBitsPerChannel == 16 && asbd.mBytesPerFrame == chVar * 2)
            type = 2;                                  // int16
    }
    ctx->channels = asbd.mChannelsPerFrame;
    ctx->interleaved = interleaved;
    ctx->formatType = type;
    os_log(_SVLog, "PCM format supported=%u bits=%u channels=%u status=%d",
           type, asbd.mBitsPerChannel, asbd.mChannelsPerFrame, st);
}

// @0x1a6d4 — 逐样本缩放（float32/int16，交错/非交错），峰值审计一次性锁存
static void _SVPCMScaleBuffer(float gain, AudioBufferList *ioData, UInt32 frames,
                              SVPCMContext *ctx) {
    if (ctx->formatType == 0 || ctx->channels == 0 || !ioData
        || ioData->mNumberBuffers == 0 || ioData->mNumberBuffers > 0x21) return;
    float peakIn = 0, peakOut = 0;
    for (UInt32 b = 0; b < ioData->mNumberBuffers && b < 0x21; b++) {
        AudioBuffer *buf = &ioData->mBuffers[b];
        if (!buf->mData) continue;
        UInt32 perBufCh = ctx->interleaved ? ctx->channels : 1;
        int bytesPer = ctx->formatType == 1 ? 4 : 2;
        size_t samples = buf->mDataByteSize / bytesPer;
        size_t cap = (size_t)frames * perBufCh;
        if (samples > cap) samples = cap;
        float *f32 = buf->mData;
        int16_t *s16 = buf->mData;
        for (size_t i = 0; i < samples; i++) {
            float v = ctx->formatType == 1 ? f32[i] : (float)s16[i] / 32768.0f;
            float scaled = v * gain;
            if (ctx->formatType == 1) f32[i] = scaled;
            else s16[i] = (int16_t)(int)(scaled * 32768.0f);
            if (fabsf(v) > peakIn) peakIn = fabsf(v);
            if (fabsf(scaled) > peakOut) peakOut = fabsf(scaled);
        }
    }
    ctx->peakIn = peakIn;
    ctx->peakOut = peakOut;
    ctx->renderCount++;
    if (!ctx->diagLatched) {
        ctx->diagGain = gain;
        ctx->diagPeakIn = peakIn;
        ctx->diagPeakOut = peakOut;
        ctx->diagCount++;
        ctx->diagLatched = 1;
    }
}

// @0x1a1f4 — render callback：先调原回调，再按策略缩放（实时线程：不记日志不碰文件）
// 【偏离原版】原版在「见过托管播放器且未绑 notify」时放弃缩放（gain 恒 1）——该启发式在
// 「响声走 RemoteIO、进程里又存在 AVPlayer 对象」的应用（抖音系）上必然失效（diag 实锤）。
// 三条管线（AVPlayer 音量 / AudioQueue 参数 / RemoteIO 缓冲）样本级互不重叠，
// 各缩一次不会叠加；汽水型「应用自己把 setVolume 镜像进渲染缓冲」的特例由 ForcePCM
// 关掉播放器缩放来防叠加。同 unit 的回调/notify 双路仍由 notifySkip 互斥。
static OSStatus _SVPCMRender(void *refcon, AudioUnitRenderActionFlags *flags,
                             const AudioTimeStamp *ts, UInt32 bus, UInt32 frames,
                             AudioBufferList *ioData) {
    SVPCMContext *ctx = refcon;
    OSStatus st = ctx->origCB(ctx->refcon, flags, ts, bus, frames, ioData);
    if (st == 0 && ioData) {
        _SVPCMTotalRendered++;
        if (!ctx->notifySkip) _SVPCMScaleBuffer(_SVOutputGain(), ioData, frames, ctx);
    }
    return st;
}

// @0x1b1a0 — render notify：post-render (flags|8, 非 pre) 且 bus==0 时缩放
static OSStatus _SVPCMRenderNotify(void *refcon, AudioUnitRenderActionFlags *flags,
                                   const AudioTimeStamp *ts, UInt32 bus, UInt32 frames,
                                   AudioBufferList *ioData) {
    if (bus == 0 && flags && (*flags & 8) && !(*flags & 0x100) && ioData) {
        _SVPCMScaleBuffer(_SVOutputGain(), ioData, frames, refcon);
    }
    return 0;
}

// @0x1ab94
static void _SVPCMRefresh(AudioUnit unit) {
    pthread_mutex_lock(&_SVPCMLock);
    for (int i = 0; i < _SVPCMCount; i++)
        if (_SVPCMContexts[i].unit == unit) _SVPCMFormat(&_SVPCMContexts[i]);
    pthread_mutex_unlock(&_SVPCMLock);
}

// @0x1ac4c — RemoteIO 最终输出绑定：挂 render notify → _SVPreferPCM=1 → 策略同步。
// 【偏离原版】原版在「无队列且没见过托管播放器」才绑——抖音系（有 AVPlayer 对象但响声走
// RemoteIO）被这道门挡死（diag 实锤 PCMBIND 从未出现）。托管/队列与 RemoteIO 是不同管线，
// 同时缩放不叠加，故撤掉这两道门；ForcePCM（汽水）保留不绑。
static void _SVPCMBindOutput(AudioUnit unit) {
    if (_SVForcePCM || !_SVUnitAddRenderNotify) return;

    AudioComponent comp = AudioComponentInstanceGetComponent(unit);
    if (!comp) return;
    AudioComponentDescription desc;
    memset(&desc, 0, sizeof(desc));
    if (AudioComponentGetDescription(comp, &desc) != 0
        || desc.componentType != 'auou' || desc.componentSubType != 'rioc') return;

    SVPCMContext *slot = NULL;
    pthread_mutex_lock(&_SVPCMLock);
    for (int i = 0; i < _SVPCMCount; i++)
        if (_SVPCMContexts[i].unit == unit && _SVPCMContexts[i].notifySkip) {
            pthread_mutex_unlock(&_SVPCMLock);
            return;
        }
    if (_SVPCMCount < 256) {
        slot = &_SVPCMContexts[_SVPCMCount++];
        slot->unit = unit;
        slot->bindSlot = 1;   // bindOutput 槽：走 notify 缩放
    }
    pthread_mutex_unlock(&_SVPCMLock);
    if (!slot) return;
    _SVPCMFormat(slot);
    if (slot->formatType == 0) return;
    OSStatus st = _SVUnitAddRenderNotify(unit, _SVPCMRenderNotify, slot);
    if (st == 0) {
        BOOL was = _SVPreferPCM;
        _SVPreferPCM = YES;
        if (!was) _SVOutputStrategyChanged();
    }
    slot->notifySkip = (st == 0);
    if (st == 0) {
        pthread_mutex_lock(&_SVPCMLock);
        for (int i = 0; i < _SVPCMCount; i++)
            if (_SVPCMContexts[i].unit == unit && _SVPCMContexts[i].origCB)
                _SVPCMContexts[i].notifySkip = 1;
        pthread_mutex_unlock(&_SVPCMLock);
    }
    os_log(_SVLog, "RemoteIO final-output binding status=%d", st);
    SVDBG(PCMBIND, (uint32_t)(slot - _SVPCMContexts) + 1,
          slot->formatType | ((uint32_t)(st & 0xF) << 4));
}

// @0x197ac — AudioUnitSetProperty：拦 SetRenderCallback(0x17, scope1, el0, 0x10)，
// 组件为 RemoteIO 时换成自己的 _SVPCMRender（链式保留原回调）
static OSStatus _SVPCMSetProperty(AudioUnit unit, AudioUnitPropertyID prop,
                                  AudioUnitScope scope, AudioUnitElement el,
                                  void *data, UInt32 size) {
    if (prop == 0x17 && scope == 1 && el == 0 && data && size == sizeof(AURenderCallbackStruct)) {
        AURenderCallbackStruct *cb = data;
        AudioComponent comp = AudioComponentInstanceGetComponent(unit);
        AudioComponentDescription desc;
        memset(&desc, 0, sizeof(desc));
        BOOL remoteIO = comp
            && AudioComponentGetDescription(comp, &desc) == 0
            && desc.componentType == 'auou' && desc.componentSubType == 'rioc'
            && cb->inputProc && cb->inputProc != _SVPCMRender;
        if (!remoteIO)
            return _SVUnitProperty(unit, prop, scope, el, data, size);

        pthread_mutex_lock(&_SVPCMLock);
        if (_SVPCMCount < 256) {
            SVPCMContext *ctx = &_SVPCMContexts[_SVPCMCount++];
            ctx->unit = unit;
            ctx->origCB = cb->inputProc;
            ctx->refcon = cb->inputProcRefCon;
            // 同 unit 已绑定成功的 notify 槽 → 本回调槽让位（notify 统一缩放，防二次缩放）
            for (int i = 0; i < _SVPCMCount; i++)
                if (_SVPCMContexts[i].unit == unit && _SVPCMContexts[i].bindSlot
                    && _SVPCMContexts[i].notifySkip)
                    ctx->notifySkip = 1;
            pthread_mutex_unlock(&_SVPCMLock);
            _SVPCMFormat(ctx);
            AURenderCallbackStruct ours = {.inputProc = _SVPCMRender, .inputProcRefCon = ctx};
            OSStatus st = _SVUnitProperty(unit, prop, scope, el, &ours, sizeof(ours));
            os_log(_SVLog, "RemoteIO PCM callback installed=%d status=%d", st == 0, st);
            SVDBG(PCMCB, (uint32_t)(ctx - _SVPCMContexts) + 1,
                  (uint32_t)ctx->formatType | ((uint32_t)(ctx->notifySkip ? 1 : 0) << 4)
                  | ((uint32_t)(st & 0xFF) << 8));
            return st;
        }
        pthread_mutex_unlock(&_SVPCMLock);
        return _SVUnitProperty(unit, prop, scope, el, data, size);
    }
    return _SVUnitProperty(unit, prop, scope, el, data, size);
}

// @0x19bf8 / @0x19c54 / @0x19c90 / @0x19df8
static OSStatus _SVPCMInitialize(AudioUnit unit) {
    OSStatus st = _SVUnitInitialize(unit);
    if (st == 0) { _SVPCMRefresh(unit); _SVPCMBindOutput(unit); }
    return st;
}
static OSStatus _SVPCMStart(AudioUnit unit) {
    _SVPCMRefresh(unit);
    _SVPCMBindOutput(unit);
    return _SVOutputStart(unit);
}
static OSStatus _SVPCMStop(AudioUnit unit) {
    OSStatus st = _SVOutputStopOriginal(unit);
    _SVOutputStops++;
    os_log(_SVLog, "AudioOutputUnitStop requested status=%d total=%lu", st,
           (unsigned long)_SVPCMTotalRendered);
    return st;
}
static OSStatus _SVPCMDispose(AudioComponentInstance unit) {
    pthread_mutex_lock(&_SVPCMLock);
    for (int i = 0; i < _SVPCMCount; i++) {
        SVPCMContext *ctx = &_SVPCMContexts[i];
        if (ctx->unit == unit && ctx->bindSlot && ctx->notifySkip
            && _SVUnitRemoveRenderNotify
            && _SVUnitRemoveRenderNotify(unit, _SVPCMRenderNotify, ctx) == 0) {
            ctx->notifySkip = 0;
        }
    }
    pthread_mutex_unlock(&_SVPCMLock);
    OSStatus st = _SVPCMDisposeOriginal(unit);
    if (st == 0) {
        pthread_mutex_lock(&_SVPCMLock);
        for (int i = 0; i < _SVPCMCount; i++)
            if (_SVPCMContexts[i].unit == unit) _SVPCMContexts[i].unit = NULL;
        pthread_mutex_unlock(&_SVPCMLock);
    }
    return st;
}

// @0x1b2a8 — 策略变化 → 主队列重读状态
static void _SVOutputStrategyChanged(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        _SVReadState();
        os_log(_SVLog, "output strategy synchronized app=%{public}@ pcm=%d gain=%.4f",
               _SVBundle, _SVPreferPCM, _SVAppGain);
    });
}

// @0x13240 — C 层 hook 安装（dlsym(RTLD_DEFAULT) → MSHookFunction），返回装上的个数
static int _SVInstallOutputHooks(void) {
    _SVUnitAddRenderNotify = dlsym(RTLD_DEFAULT, "AudioUnitAddRenderNotify");
    _SVUnitRemoveRenderNotify = dlsym(RTLD_DEFAULT, "AudioUnitRemoveRenderNotify");
    struct { const char *sym; void *repl; void **orig; } hooks[] = {
        {"AudioQueueNewOutput", (void *)_SVQueueCreate, (void **)&_SVQueueNewOutput},
        {"AudioQueueSetParameter", (void *)_SVQueueVolume, (void **)&_SVQueueSet},
        {"AudioQueueStart", (void *)_SVQueueBegin, (void **)&_SVQueueStart},
        {"AudioQueueDispose", (void *)_SVQueueClose, (void **)&_SVQueueDispose},
        {"AudioUnitSetProperty", (void *)_SVPCMSetProperty, (void **)&_SVUnitProperty},
        {"AudioUnitInitialize", (void *)_SVPCMInitialize, (void **)&_SVUnitInitialize},
        {"AudioOutputUnitStart", (void *)_SVPCMStart, (void **)&_SVOutputStart},
        {"AudioOutputUnitStop", (void *)_SVPCMStop, (void **)&_SVOutputStopOriginal},
        {"AudioComponentInstanceDispose", (void *)_SVPCMDispose, (void **)&_SVPCMDisposeOriginal},
    };
    int installed = 0;
    for (int i = 0; i < (int)(sizeof(hooks) / sizeof(hooks[0])); i++) {
        void *fn = dlsym(RTLD_DEFAULT, hooks[i].sym);
        if (fn) { MSHookFunction(fn, hooks[i].repl, hooks[i].orig); installed++; }
        os_log(_SVLog, "audio hook %{public}s=%d", hooks[i].sym, fn != NULL);
    }
    return installed;
}

#pragma mark - 启动胶囊（@0x15650：app 收到首次状态下发时在当前 key 窗口左缘显示 2 秒的
// 系统音量胶囊——填充高度=系统音量 + 「系 N%」+ 喇叭图标，随后 0.2s 淡出移除）

static BOOL _SVStartupShown = NO;
static int _SVStartupAppearanceToken = -1;

static void _SVShowStartupHUD(void) {
    BOOL proceed = YES;
    if (_SVStartupShown) {
        proceed = NO;
    } else if (_SVActive) {
        proceed = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    }
    if (!proceed) return;
    UIWindow *key = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *scene = (UIWindowScene *)s;
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in scene.windows)
            if (w.isKeyWindow) { key = w; break; }
        if (key) break;
    }
    if (!key) return;
    _SVStartupShown = YES;

    if (_SVStartupAppearanceToken < 0)
        notify_register_check(SV_NOTIF_APPEARANCE_STATE.UTF8String, &_SVStartupAppearanceToken);
    float opacity = 0.7f;
    unsigned long long st = 0;
    if (_SVStartupAppearanceToken >= 0
        && notify_get_state(_SVStartupAppearanceToken, &st) == 0
        && (st >> 63) & 1) {
        opacity = _SVClamp((float)(uint16_t)st / 10000.0f);
    }
    float sysVolume = _SVClamp(AVAudioSession.sharedInstance.outputVolume);

    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:nil];
    pill.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    blur.frame = CGRectMake(0, 0, SV_CAPSULE_W, SV_CAPSULE_H);
    blur.autoresizingMask = 0x12;
    blur.alpha = opacity;
    blur.userInteractionEnabled = NO;
    [pill.contentView addSubview:blur];
    pill.accessibilityIdentifier = @"SVStartupHUD";
    pill.isAccessibilityElement = YES;
    pill.accessibilityLabel = [NSString stringWithFormat:SV_STR_SYS_MEDIA, sysVolume * 100.0f];
    pill.userInteractionEnabled = NO;
    pill.layer.cornerRadius = SV_CAPSULE_RADIUS;
    pill.clipsToBounds = YES;
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    [key addSubview:pill];
    [NSLayoutConstraint activateConstraints:@[
        [pill.leadingAnchor constraintEqualToAnchor:key.safeAreaLayoutGuide.leadingAnchor
                                           constant:SV_WINDOW_INSET_X],
        [pill.centerYAnchor constraintEqualToAnchor:key.centerYAnchor constant:-80.0],
        [pill.widthAnchor constraintEqualToConstant:SV_CAPSULE_W],
        [pill.heightAnchor constraintEqualToConstant:SV_CAPSULE_H],
    ]];
    UIView *content = pill.contentView;

    // 填充条：自底部起，高度 = 胶囊高 × 系统音量（衬底浓度与 HUD 胶囊同参，改动 B）
    UIView *tint = [[UIView alloc] init];
    tint.backgroundColor = [UIColor colorWithRed:SV_TINT_R green:SV_TINT_G blue:SV_TINT_B
                                           alpha:opacity * SV_TINT_FACTOR];
    tint.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:tint];
    [NSLayoutConstraint activateConstraints:@[
        [tint.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [tint.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [tint.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [tint.heightAnchor constraintEqualToAnchor:content.heightAnchor multiplier:sysVolume],
    ]];

    UILabel *label = [[UILabel alloc] init];
    label.text = [NSString stringWithFormat:SV_STR_SYS_FMT, sysVolume * 100.0f];
    label.textAlignment = NSTextAlignmentCenter;
    label.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightBold];
    label.textColor = UIColor.labelColor;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.65;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:1.0],
        [label.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-1.0],
        [label.topAnchor constraintEqualToAnchor:content.topAnchor constant:55.0],
        [label.heightAnchor constraintEqualToConstant:24.0],
    ]];

    UIImageView *icon = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"speaker.wave.2.fill"]];
    icon.tintColor = UIColor.labelColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:icon];
    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [icon.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-12.0],
        [icon.widthAnchor constraintEqualToConstant:20.0],
        [icon.heightAnchor constraintEqualToConstant:20.0],
    ]];

    os_log(_SVLog, "startup HUD app=%{public}@ volume=%.3f", _SVBundle, sysVolume);
    SVDBG(STARTUP, _SVQ16(opacity), (uint32_t)lroundf(sysVolume * 100.0f));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.2 animations:^{ pill.alpha = 0; }
                         completion:^(BOOL finished){ [pill removeFromSuperview]; }];
    });
}

#pragma mark - 前台信标（@0x15584 / block 359 @0x16ac4）

// @0x15584 — 前台时刻（µs）写入 <bundle>/foreground；HUD 据此判「在前台」
static void _SVPublishForeground(void) {
    if (_SVForegroundToken >= 0)
        notify_set_state(_SVForegroundToken,
                         (long)(NSProcessInfo.processInfo.systemUptime * 1000000.0));
}

// block 359 — 令牌注册后的首次上报（仅当此刻已在前台）
static void _SVPublishForegroundIfActive(void) {
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        _SVPublishForeground();
        notify_post(SV_NOTIF_FOREGROUND_CHANGED.UTF8String);
    }
}

#pragma mark - app 分支统一安装入口（Tweak.xm %ctor 调用；顺序照原版 _SVInitialize @0x4782）

void SVAudioEngineInstall(void) {
    dispatch_queue_t mainQ = dispatch_get_main_queue();
    _SVPreferPCM = NO;

    // block 340 @0x12a6c — 窗口出现/成 key/应用激活时补装双指下滑手势
    dispatch_async(mainQ, ^{ _SVStartSwipeObservation(); });

    // block 342/344 @0x12a94 — 2s×30 次状态自证（原版 os_log；这里同时中继给 SpringBoard 日志）
    dispatch_async(mainQ, ^{
        __block int remaining = 30;
        [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
            unsigned long long state = 0;
            BOOL valid = _SVToken >= 0 && notify_get_state(_SVToken, &state) == 0
                         && (state >> 63) & 1;
            os_log(_SVLog, "LurosLoaded %{public}s app=%{public}@ active=%d gain=%.3f players=%lu "
                   "stateStatus=%d stateValid=%d renderer=%d/%ld",
                   "da56d5f3-8316-4d77-bdc2-049a82d62e7a", _SVBundle, _SVActive, _SVAppGain,
                   (unsigned long)_SVPlayers.count, _SVToken >= 0 ? 0 : -1, valid,
                   _SVRendererVolumeOriginal != nil, (long)_SVRendererBuffers);
            _SVPCMDiagnostics();
            int queues = 0;
            pthread_mutex_lock(&_SVOutputLock);
            for (int i = 0; i < 64; i++) if (_SVQueues[i]) queues++;
            pthread_mutex_unlock(&_SVOutputLock);
            int cbSlots = 0, bindSlots = 0, pcmCount = 0;
            pthread_mutex_lock(&_SVPCMLock);
            pcmCount = _SVPCMCount;
            for (int i = 0; i < pcmCount; i++) {
                if (_SVPCMContexts[i].origCB) cbSlots++;
                if (_SVPCMContexts[i].bindSlot && _SVPCMContexts[i].notifySkip) bindSlots++;
            }
            pthread_mutex_unlock(&_SVPCMLock);
            SVDBG(TICK, (uint32_t)(_SVPlayers.count & 0xFF)
                    | ((uint32_t)(_SVRenderers.count & 0xFF) << 8),
                  (uint32_t)(_SVPreferPCM ? 1 : 0) | ((_SVForcePCM ? 1 : 0) << 1)
                  | ((_SVManagedPlayerSeen ? 1 : 0) << 2) | ((_SVActive ? 1 : 0) << 3)
                  | ((uint32_t)(queues & 0xF) << 4));
            SVDBG(TICK2, (uint32_t)(_SVPCMTotalRendered & 0xFFFF),
                  (uint32_t)(cbSlots & 0xF) | ((uint32_t)(bindSlots & 0xF) << 4)
                  | ((uint32_t)(pcmCount & 0xFF) << 8));
            if (--remaining == 0) [timer invalidate];
        }];
    });

    // C 层 hook（先装：后续任何音频调用都会经过）
    int cHooks = _SVInstallOutputHooks();

    // 生命周期观察者（blocks 346/348/352/354）
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    NSOperationQueue *mainOpQ = NSOperationQueue.mainQueue;
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
        usingBlock:^(NSNotification *n) {
            NSInteger s = UIApplication.sharedApplication.applicationState;
            os_log(_SVLog, "app will resign active app=%{public}@ state=%ld", _SVBundle, (long)s);
            SVDBG(LIFECYCLE, 1, (uint32_t)s);
        }];
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:mainOpQ
        usingBlock:^(NSNotification *n) {
            _SVReadStateFrom(_SVDefaultToken);   // 后台回落到「默认增益」
            notify_post([_SVChannel(_SVBundle) stringByAppendingString:SV_CHANNEL_BG].UTF8String);
            os_log(_SVLog, "app entered background app=%{public}@ active=%d mix=%d category=%{public}@",
                   _SVBundle, _SVActive, _SVMix, AVAudioSession.sharedInstance.category);
            SVDBG(LIFECYCLE, 2, (uint32_t)UIApplication.sharedApplication.applicationState);
            // block 351 @0x14964 — 后台 PCM 探针（2s×10 次，纯诊断；回前台即停）
            long gen = ++_SVBackgroundProbeGeneration;
            __block long total = _SVPCMTotalRendered;
            __block int remaining = 10;
            [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
                BOOL stop = YES;
                if (gen == _SVBackgroundProbeGeneration)
                    stop = UIApplication.sharedApplication.applicationState
                           != UIApplicationStateBackground;
                if (stop) { [timer invalidate]; return; }
                os_log(_SVLog, "background probe app=%{public}@ pcmDelta=%ld total=%ld",
                       _SVBundle, _SVPCMTotalRendered - total, total);
                total = _SVPCMTotalRendered;
                if (--remaining == 0) [timer invalidate];
            }];
        }];
    [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
        usingBlock:^(NSNotification *n) {
            os_log(_SVLog, "app will enter foreground app=%{public}@", _SVBundle);
            _SVRefreshMixState();
            _SVRepairMix(AVAudioSession.sharedInstance);
            SVDBG(LIFECYCLE, 3, (uint32_t)UIApplication.sharedApplication.applicationState);
        }];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:mainOpQ
        usingBlock:^(NSNotification *n) {
            _SVPublishForeground();
            notify_post(SV_NOTIF_FOREGROUND_CHANGED.UTF8String);
            notify_post(SV_NOTIF_HELLO.UTF8String);
            _SVRefreshAppSwipes();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                _SVReadState();
                _SVShowStartupHUD();
            });
            SVDBG(LIFECYCLE, 4, (uint32_t)UIApplication.sharedApplication.applicationState);
        }];

    // 弱引用表 + <bundle>/running：注册即报 pid（connected 信标，HUD 判定「已连接」）
    _SVPlayers = [NSHashTable weakObjectsHashTable];
    if (notify_register_check([_SVChannel(_SVBundle) stringByAppendingString:SV_CHANNEL_RUN].UTF8String,
                              &_SVRunningToken) == 0)
        notify_set_state(_SVRunningToken, getpid());
    // <bundle>/foreground：前台时刻（µs），HUD 据此判「在前台」；注册成功才做首报
    if (notify_register_check([_SVChannel(_SVBundle) stringByAppendingString:SV_CHANNEL_FG].UTF8String,
                              &_SVForegroundToken) == 0)
        dispatch_async(mainQ, ^{ _SVPublishForegroundIfActive(); });

    // ObjC 钩子（_SVHook 探测后 MSHookMessageEx）
    Class AVPlayerCls = [AVPlayer class];
    _SVHook(AVPlayerCls, "setVolume:", (IMP)_SVSetPlayer, (void **)&_SVPlayerVolume);
    _SVHook(AVPlayerCls, "setRate:", (IMP)_SVSetRate, (void **)&_SVRate);
    _SVHook(AVPlayerCls, "setAudiovisualBackgroundPlaybackPolicy:",
            (IMP)_SVSetBackgroundPolicy, (void **)&_SVBackgroundPolicyOriginal);
    _SVHook(AVPlayerCls, "play", (IMP)_SVPlayerPlay, (void **)&_SVPlayerPlayOriginal);
    _SVHook(AVPlayerCls, "pause", (IMP)_SVPlayerPause, (void **)&_SVPlayerPauseOriginal);
    // AVPlayerRateDidChange（block 372 日志）
    [nc addObserverForName:AVPlayerRateDidChangeNotification object:nil queue:nil
        usingBlock:^(NSNotification *n) {
            os_log(_SVLog, "player rate changed app=%{public}@ reason=%{public}@",
                   _SVBundle, n.userInfo[AVPlayerRateDidChangeReasonKey]);
        }];
    _SVRenderers = [NSHashTable weakObjectsHashTable];
    Class renderer = NSClassFromString(@"AVSampleBufferAudioRenderer");
    _SVHook(renderer, "setVolume:", (IMP)_SVSetRendererVolume,
            (void **)&_SVRendererVolumeOriginal);
    _SVHook(renderer, "enqueueSampleBuffer:", (IMP)_SVEnqueueRenderer,
            (void **)&_SVRendererEnqueueOriginal);
    Class audioPlayer = [AVAudioPlayer class];
    _SVHook(audioPlayer, "setVolume:", (IMP)_SVSetAudio, (void **)&_SVAudioVolume);
    _SVHook(audioPlayer, "setVolume:fadeDuration:", (IMP)_SVFade, (void **)&_SVAudioFade);
    _SVHook(audioPlayer, "play", (IMP)_SVStart, (void **)&_SVPlay);
    _SVHook(audioPlayer, "playAtTime:", (IMP)_SVStartTimed, (void **)&_SVTimedPlay);
    Class session = [AVAudioSession class];
    _SVHook(session, "setCategory:withOptions:error:",
            (IMP)_SVSetCategory, (void **)&_SVCategory);
    _SVHook(session, "setCategory:mode:options:error:",
            (IMP)_SVSetModeCategory, (void **)&_SVModeCategory);
    _SVHook(session, "setCategory:error:",
            (IMP)_SVSetSimpleCategory, (void **)&_SVSimpleCategory);
    _SVHook(session, "setCategory:mode:routeSharingPolicy:options:error:",
            (IMP)_SVSetPolicyCategory, (void **)&_SVPolicyCategory);
    _SVHook(session, "setActive:error:", (IMP)_SVSetActive, (void **)&_SVActiveOriginal);
    _SVHook(session, "setActive:withOptions:error:",
            (IMP)_SVSetActiveOptions, (void **)&_SVActiveOptionsOriginal);
    // AVAudioSessionInterruption（block 395 日志）
    [nc addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil
        usingBlock:^(NSNotification *n) {
            os_log(_SVLog, "session interruption type=%ld reason=%ld",
                   (long)[n.userInfo[AVAudioSessionInterruptionTypeKey] integerValue],
                   (long)[n.userInfo[AVAudioSessionInterruptionReasonKey] integerValue]);
        }];

    // <bundle>/defaults：HUD 请求重发保存的 level（后台回落时读它）
    notify_register_check([_SVChannel(_SVBundle) stringByAppendingString:SV_CHANNEL_DEF].UTF8String,
                          &_SVDefaultToken);

    // 主通道 + 首读 + hello + 2s bindingTimer 自愈（block 398/399）
    if (notify_register_dispatch(_SVChannel(_SVBundle).UTF8String, &_SVToken, mainQ,
                                 ^(int t) { _SVReadState(); }) == 0) {
        _SVReadState();
        notify_post(SV_NOTIF_HELLO.UTF8String);
        _SVBindingTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, mainQ);
        dispatch_source_set_timer(_SVBindingTimer,
                                  dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                                  2 * NSEC_PER_SEC, 250 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(_SVBindingTimer, ^{
            unsigned long long state = 0;
            if (_SVToken >= 0 && notify_get_state(_SVToken, &state) == 0 && (state >> 63) & 1) {
                if (state != _SVLastState) { _SVLastState = state; _SVReadState(); }
            } else {
                notify_post(SV_NOTIF_HELLO.UTF8String);  // HUD 不在场 → 重新登记
            }
        });
        dispatch_resume(_SVBindingTimer);
    }

    // 装载情况一次性上报（LOAD）
    uint32_t objMap =
        (uint32_t)(_SVPlayerVolume != nil) | ((uint32_t)(_SVRate != nil) << 1)
        | ((uint32_t)(_SVBackgroundPolicyOriginal != nil) << 2)
        | ((uint32_t)(_SVPlayerPlayOriginal != nil) << 3)
        | ((uint32_t)(_SVPlayerPauseOriginal != nil) << 4)
        | ((uint32_t)(_SVRendererVolumeOriginal != nil) << 5)
        | ((uint32_t)(_SVRendererEnqueueOriginal != nil) << 6)
        | ((uint32_t)(_SVAudioVolume != nil) << 7) | ((uint32_t)(_SVAudioFade != nil) << 8)
        | ((uint32_t)(_SVPlay != nil) << 9) | ((uint32_t)(_SVTimedPlay != nil) << 10)
        | ((uint32_t)(_SVCategory != nil) << 11) | ((uint32_t)(_SVModeCategory != nil) << 12)
        | ((uint32_t)(_SVSimpleCategory != nil) << 13)
        | ((uint32_t)(_SVPolicyCategory != nil) << 14)
        | ((uint32_t)(_SVActiveOriginal != nil) << 15);
    uint32_t tokMap = (uint32_t)(_SVRunningToken >= 0) | ((uint32_t)(_SVForegroundToken >= 0) << 1)
        | ((uint32_t)(_SVDefaultToken >= 0) << 2) | ((uint32_t)(_SVToken >= 0) << 3);
    SVDBG(LOAD, objMap, (uint32_t)(_SVActiveOptionsOriginal != nil)
                         | ((uint32_t)cHooks << 4) | (tokMap << 8));
}

#pragma mark - _SVHook（@0x16b40：探测后 MSHookMessageEx，支持类方法）

void _SVHook(Class cls, const char *sel, IMP newImp, void **origOut) {
    if (!cls) return;
    SEL s = sel_registerName(sel);
    Method m = class_getInstanceMethod(cls, s);
    if (!m) m = class_getClassMethod(cls, s);
    if (m) MSHookMessageEx(cls, s, newImp, (IMP *)origOut);
}
