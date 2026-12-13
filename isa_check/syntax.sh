#!/bin/bash
# syntax.sh — 本地语法自检（WSL clang19 -fsyntax-only；正式构建仍只在仓库 CI/Apple 工具链）
# 用法: MSYS_NO_PATHCONV=1 wsl bash -c 'bash /mnt/d/WorkBudy/iOS-Tweaks/SuperVolume-Re/isa_check/syntax.sh'
set -u
CC=~/tc19/linux/iphone/bin/clang
THEOS=~/theos
SDK=$THEOS/sdks/iPhoneOS16.5.sdk
PROJ=/mnt/d/WorkBudy/iOS-Tweaks/SuperVolume-Re
FLAGS="-fsyntax-only -fobjc-arc -DOBJC_OLD_DISPATCH_PROTOTYPES=1 \
 -Wno-deprecated-declarations -Wno-unused-variable -Wno-unused-function \
 -target arm64-apple-ios16.0.0 \
 -isysroot $SDK -I$SDK/usr/include -I$THEOS/include -I$THEOS/vendor/include -F$SDK/System/Library/Frameworks"
fail=0
for f in SVHUD.m SVGesture.m AudioHooks.m SVDiag.m SVInjectionSync.m SVRootListController.m SVApplicationList.m; do
  echo "=== $f"
  $CC -x objective-c $FLAGS -I"$PROJ/SRC" "$PROJ/SRC/$f" 2>&1 | head -30
  [ ${PIPESTATUS[0]} -ne 0 ] && fail=1
done
echo "=== Tweak.xm (logos 预处理后)"
perl "$THEOS/bin/logos.pl" "$PROJ/SRC/Tweak.xm" > /tmp/SVTweak.m 2>/tmp/sv_logos.err || { cat /tmp/sv_logos.err | head; fail=1; }
$CC -x objective-c $FLAGS -I"$PROJ/SRC" /tmp/SVTweak.m 2>&1 | head -40
[ ${PIPESTATUS[0]} -ne 0 ] && fail=1
echo "=== result: $([ $fail -eq 0 ] && echo OK || echo FAIL)"
exit $fail
