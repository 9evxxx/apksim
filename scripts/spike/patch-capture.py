#!/usr/bin/env python3
"""patch-capture.py IN.dylib OUT.dylib: a copy of the stock libandroid_runtime.dylib (android-all 16, build 13921718,
macOS arm64) whose picture capture survives a queued layer update whose layer is gone.

HWUI's recordLayers (SkiaPipeline.cpp) calls layerNode->getSkiaLayer()->inverseTransformInWindow.mapPoint3d() without
checking the layer, and the host CPU pipeline leaves such entries queued, so `skp` crashed on every layered screen.
The call goes through a stub written over setupMultiFrameCapture (file-based captures only, never used here) that
returns when the layer is missing. For the spike's captures only: no instance is measured with it, and it is
re-signed ad hoc. Addresses are this one binary's; the script refuses any other.
"""
import struct, subprocess, sys

CALL, MAP, STUB = 0x29ACD4, 0x292AC8, 0x29A6B0

def b(op, at, to):
    return op | (((to - at) >> 2) & 0x3FFFFFF)

data = bytearray(open(sys.argv[1], "rb").read())
if struct.unpack_from("<I", data, CALL)[0] != b(0x94000000, CALL, MAP):
    sys.exit("not the expected binary: the call to Matrix4::mapPoint3d is not where this patch expects it")
stub = [
    0xF100201F,                      # cmp x0, #8      (&nullLayer->inverseTransformInWindow)
    0x54000040,                      # b.eq +8
    b(0x14000000, STUB + 8, MAP),    # b Matrix4::mapPoint3d
    0xD65F03C0,                      # ret
]
struct.pack_into("<4I", data, STUB, *stub)
struct.pack_into("<I", data, CALL, b(0x94000000, CALL, STUB))
open(sys.argv[2], "wb").write(data)
subprocess.check_call(["codesign", "-f", "-s", "-", sys.argv[2]])
