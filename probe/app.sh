#!/bin/bash
# รันแอปทีละโหมดบน Mac แล้วส่งผลขึ้นทันทีหลังจบแต่ละโหมด: probe/app.sh "<โหมด ...>"
cd "$(dirname "$0")/.." || exit 1; mkdir -p seen; I=com.tonnamlevelup.arglasses2
send() { ( cd seen && [ -d .git ] || { cd seen && git init -qb x && git config user.name "github-actions[bot]" && git config user.email "41898282+github-actions[bot]@users.noreply.github.com"; } ); ( cd seen; for f in *.png; do [ -f "$f" ] && [ ! -f ".small-$f" ] && sips -Z 1700 "$f" >/dev/null 2>&1 && touch ".small-$f"; done; echo ".small-*" > .gitignore; git add -A; git commit -qm "app ${GITHUB_SHA::7} $1"; git push -qf "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY.git" x:seen-mac-app ) 2>&1 | tail -2; }
send build
A=$(ls -d "$PWD"/build/Build/Products/Release-maccatalyst/*.app | head -1); codesign -s - --force --deep "$A"; B="$A/Contents/MacOS/ARGlasses"
defaults write $I NSQuitAlwaysKeepsWindows -bool false; defaults write $I ApplePersistenceIgnoreState -bool true
for d in $1; do
  rm -rf ~/Library/"Saved Application State"/$I.savedState; : > seen/$d.log; echo "เริ่ม $d $(date +%T)"
  open -n -F -a "$A" --env DEMO=$d --env DUMP="$PWD/seen/$d" -o "$PWD/seen/$d.log" --stderr "$PWD/seen/$d.log" & o=$!; sleep $([ $d = vrcycle ] && echo 28 || echo 16); kill $o 2>/dev/null
  screencapture -x seen/$d-screen.png & c=$!; sleep 5; kill $c 2>/dev/null
  if pgrep -x ARGlasses >/dev/null; then echo "$d ยังอยู่" >> seen/alive.txt; pkill -TERM -x ARGlasses; sleep 1; pkill -KILL -x ARGlasses; else echo "$d ปิดเอง" >> seen/alive.txt; fi
  send $d
done
if grep -q "ปิดเอง" seen/alive.txt; then
  d=$(grep "ปิดเอง" seen/alive.txt | head -1 | cut -d' ' -f1); echo "ดีบั๊ก $d"; DEMO=$d DUMP="$PWD/seen/lldb-$d" lldb --batch -o run -k "bt 40" -k "register read rax rdi rsi" -k quit "$B" > seen/lldb-$d.txt 2>&1 & q=$!; ( sleep 90; kill -9 $q 2>/dev/null; pkill -KILL -x ARGlasses ) & wait $q; send lldb
fi
for f in $(ls -t ~/Library/Logs/DiagnosticReports/ARGlasses* 2>/dev/null | head -2); do cp "$f" "seen/crash-$(basename "$f").txt"; done; send end; cat seen/alive.txt
