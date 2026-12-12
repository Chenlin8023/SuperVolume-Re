// SVDiag.h — 调试期自证日志（设备无终端：写文件，Filza 取回判读）
// 路径 /var/mobile/Library/SuperVolumeRe/（主）或进程可写的兜底目录
// 排障收尾后整文件移除（不进发布形态）。
#import <Foundation/Foundation.h>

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
#ifdef __cplusplus
}
#endif
