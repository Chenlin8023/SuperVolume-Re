// AudioHooks.h — app 侧音频引擎对外接口（Tweak.xm 引用）

#import <Foundation/Foundation.h>
#import <os/log.h>

extern os_log_t _SVLog;
extern NSString *_SVBundle;
extern BOOL _SVForcePCM;

// app 进程音频引擎统一安装（原 _SVInitialize 非 SpringBoard 分支）
void SVAudioEngineInstall(void);

// @0x16b40 — ObjC hook 包装（探测后 MSHookMessageEx，支持类方法）
void _SVHook(Class cls, const char *sel, IMP newImp, IMP *origOut);

// substrate 入口（vendor tbd 链接 libsubstrate_roothide；手工声明避免依赖 substrate.h）
void MSHookFunction(void *symbol, void *replacement, void **original);
void MSHookMessageEx(Class _class, SEL message, IMP hook, IMP *old);

// 来自 SVHUD.m
extern NSString *_SVChannel(NSString *bundle);
