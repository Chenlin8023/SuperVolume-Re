// AudioHooks.h — app 侧音频引擎对外接口（Tweak.xm 引用）

#import <Foundation/Foundation.h>
#import <os/log.h>

extern os_log_t _SVLog;
extern NSString *_SVBundle;
extern BOOL _SVForcePCM;

#ifdef __cplusplus
extern "C" {
#endif

// app 进程音频引擎统一安装（原 _SVInitialize 非 SpringBoard 分支）
// （AudioHooks.m=纯 ObjC 编译，Tweak.xm=ObjC++；函数符号必须 C 链接）
void SVAudioEngineInstall(void);

// @0x16b40 — ObjC hook 包装（探测后 MSHookMessageEx，支持类方法；origOut 收原实现指针）
void _SVHook(Class cls, const char *sel, IMP newImp, void **origOut);

// substrate 入口（vendor tbd 链接 libsubstrate_roothide；手工声明避免依赖 substrate.h）
void MSHookFunction(void *symbol, void *replacement, void **original);
void MSHookMessageEx(Class _class, SEL message, IMP hook, IMP *old);

// 来自 SVHUD.m（.m = C 链接）
NSString *_SVChannel(NSString *bundle);

#ifdef __cplusplus
}
#endif
