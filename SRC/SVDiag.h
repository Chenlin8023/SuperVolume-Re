// SVDiag.h — 调试期自证日志（设备无终端：写文件，Filza 取回判读）
// 路径 /var/mobile/Library/SuperVolumeRe/（主）或进程可写的兜底目录
// 排障收尾后整文件移除（不进发布形态）。
#import <Foundation/Foundation.h>
#import <notify.h>

#define SVDIAG_DIR     @"/var/mobile/Library/SuperVolumeRe"
#define SVDIAG_FILE    @"diag.log"
#define SVDIAG_MAX     (256 * 1024)

#ifdef __cplusplus
extern "C" {
#endif
// 进程标签：dylib 侧带进程名（SpringBoard/各 app），面板/守护进程各自固定
void SVDiagSetTag(NSString *tag);
void SVDiagLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
// 写入成功过的实际路径（nil=全部候选路径都写不进）
NSString *SVDiagActivePath(void);
// 沙盒应用进程关闭文件落盘（兜底路径会把日志丢进应用容器）；应用侧只走中继
void SVDiagSetFileLogging(BOOL on);

// —— 应用进程 → SpringBoard 的日志中继 ——
// 沙盒应用写不了共享日志目录，而 Darwin 通知只带 64 位 state：应用侧只发事件码，
// SpringBoard 收到后解析成一行日志（pid → bundle 在 SpringBoard 侧反查）。
//   state = bit63 标记 | event(7 位)<<49 | b(16 位)<<33 | a(16 位)<<17 | pid(17 位)
#define SVDIAG_RELAY_NAME @"com.xx.superVolume/debug/relay"
enum {
    SVD_EV_LOAD = 1,      // a: ObjC 钩子位图；b: C 钩子数 | 令牌位<<4（running/fg/defaults/main）
    SVD_EV_STATE = 2,     // a: valid|takeover<<1|mix<<2|enabled<<3|preferPCM<<4|forcePCM<<5|managed<<6|fromDefaults<<7；b: gain×65535
    SVD_EV_QUEUE = 3,     // a: slot+1 | 动作<<8（1 新建 2 设音量 3 启动 4 释放）；b: 传入值×65535
    SVD_EV_PCMCB = 4,     // a: slot+1；b: formatType | skip<<4 | status<<8
    SVD_EV_PCMBIND = 5,   // a: slot+1；b: formatType | status<<4
    SVD_EV_TICK = 7,      // a: players | renderers<<8；b: preferPCM|forcePCM<<1|managed<<2|active<<3|queues<<4(4 位)|cbSlots<<8(4 位)
    SVD_EV_TICK2 = 8,     // a: renderTotal 低 16 位；b: bindSlots | bindSkip<<4 | pcmCount<<8
    SVD_EV_PLAYER = 9,    // a: kind（1 AVPlayer 2 AVAudioPlayer 3 Renderer）| preferPCM<<4；b: base×65535（每类只报前几次）
    SVD_EV_SESSION = 10,  // a: active|ok<<1|mix<<2|categoryCode<<3(4 位)|policy<<7(3 位)；b: options 低 16 位
    SVD_EV_POLICY = 11,   // a: variant(1-4)|mix<<4|eligible<<5|changed<<6；b: options 低 16 位
    SVD_EV_REPAIR = 12,   // a: eligible|called<<1|ok<<2；b: error code
    SVD_EV_FG = 13,       // a: applicationState
    SVD_EV_STARTUP = 14,  // a: 不透明度×65535；b: 系统音量×100
    SVD_EV_LIFECYCLE = 15 // a: 1 resignActive 2 enterBackground 3 enterForeground 4 becomeActive；b: applicationState
};
// 应用进程：发一条事件码（同一事件前 6 次必发，之后每 64 次发一次；不得在实时音频线程调用）
void SVDiagRelay(uint32_t event, uint32_t a, uint32_t b);
// SpringBoard：把中继 state 解析成一行日志
void SVDiagRelayLog(uint64_t state, NSString *bundle);
#ifdef __cplusplus
}
#endif
