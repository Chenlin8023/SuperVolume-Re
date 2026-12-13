#!/bin/bash
# _collect.sh — 解包 CI deb → 取三个二进制到 isa_check/ → 跑终审（CI 出包后的固定流程）
set -e
P=/mnt/d/WorkBudy/iOS-Tweaks/SuperVolume-Re
DEB=$(find "$P/_art" -name '*.deb' | head -1)
rm -rf /tmp/svunp
dpkg-deb -R "$DEB" /tmp/svunp
echo "--- package tree:"
find /tmp/svunp -type f | sed 's|/tmp/svunp/||'
cp /tmp/svunp/Library/MobileSubstrate/DynamicLibraries/SuperVolume.dylib "$P/isa_check/SuperVolume.dylib"
cp /tmp/svunp/Library/PreferenceBundles/SuperVolumePrefs.bundle/SuperVolumePrefs "$P/isa_check/SuperVolumePrefs"
cp /tmp/svunp/usr/libexec/SVInjectionSync "$P/isa_check/SVInjectionSync"
echo "--- packaged TweakInject filter:"
cat /tmp/svunp/usr/lib/TweakInject/SuperVolume.plist 2>/dev/null || echo "(absent)"
echo "--- audit:"
cd "$P"
python3 -I isa_check/audit.py
