#!/bin/bash
# สร้างและรันตัวทดลองเล็กบน Mac: probe/run.sh <out>
O=$1; mkdir -p "$O" out; sed -e 's/^import UIKit$/import AppKit/' App/Canvas.swift > probe/Canvas.swift; cp App/Card.swift probe/Card.swift
xcrun clang -fobjc-arc -O1 -target $(uname -m)-apple-macos15.0 -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -c probe/heap.m -o probe/heap.o > "$O/heap-build.txt" 2>&1 || grep error "$O/heap-build.txt"
xcrun swiftc -swift-version 5 -O -parse-as-library -target $(uname -m)-apple-macos15.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" probe/probe.swift probe/Canvas.swift probe/Card.swift probe/heap.o -o probe/run > "$O/probe-build.txt" 2>&1 || { grep error "$O/probe-build.txt"; exit 0; }
for m in gpu canvas nonar nonar-early; do
  ./probe/run $m > "$O/probe-$m.txt" 2>&1 & p=$!; ( sleep 60; kill -9 $p 2>/dev/null ) & w=$!; wait $p; r=$?; kill $w 2>/dev/null; echo "PROBE จบด้วยรหัส $r" >> "$O/probe-$m.txt"; echo "== $m"; grep -a "PROBE\|atal" "$O/probe-$m.txt"
done
for m in canvas nonar; do
  ( lldb --batch -o "run $m" -k "bt 25" -k "register read" -k "disassemble --start-address '\$pc-60' --count 26" -k "quit" ./probe/run > "$O/lldb-$m.txt" 2>&1 & p=$!; ( sleep 120; kill -9 $p 2>/dev/null ) & w=$!; wait $p; kill $w 2>/dev/null )
  echo "== lldb $m"; grep -vE "warning" "$O/lldb-$m.txt" | head -80
done
sysctl -a 2>/dev/null | grep -E "^hw\.|machdep.cpu.brand|kern.hv" > "$O/sysctl.txt"; ioreg -l -w0 2>/dev/null | grep -iE "gpu-core|IOGPU|Paravirt|MetalPlugin" | cut -c1-200 | head -40 > "$O/ioreg.txt"
cp out/canvas-*.png "$O/" 2>/dev/null; sleep 6; for f in $(ls -t ~/Library/Logs/DiagnosticReports/run-* 2>/dev/null | head -3); do cp "$f" "$O/crash-$(basename "$f").txt"; done; true
