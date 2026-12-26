#!/bin/bash
# รันแอปทีละโหมดบน Mac แล้วส่งผลขึ้นทันทีหลังจบแต่ละโหมด: probe/app.sh "<โหมด ...>"
cd "$(dirname "$0")/.." || exit 1; mkdir -p seen; I=com.tonnamlevelup.arglasses2
send() {
  ( cd seen || exit; [ -d .git ] || { git init -qb x; git config user.name "github-actions[bot]"; git config user.email "41898282+github-actions[bot]@users.noreply.github.com"; echo ".small-*" > .gitignore; }
    for f in *-screen.png; do [ -f "$f" ] && [ ! -f ".small-$f" ] && sips -Z 1700 "$f" >/dev/null 2>&1 && touch ".small-$f"; done
    git add -A; git commit -qm "app ${GITHUB_SHA::7} $1"; git push -qf "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY.git" x:seen-mac-app ) 2>&1 | tail -2
}
send build
A=$(ls -d "$PWD"/build/Build/Products/Release-maccatalyst/*.app | head -1); mkdir -p /tmp/apps
# แต่ละโหมดใช้สำเนาคนละชื่อ macOS จะได้ไม่จำสถานะหน้าต่างของรอบก่อน
make() { rm -rf "/tmp/apps/$1.app"; cp -R "$A" "/tmp/apps/$1.app"; /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.tonnamlevelup.test.$1" "/tmp/apps/$1.app/Contents/Info.plist"; codesign -s - --force --deep "/tmp/apps/$1.app" 2>/dev/null; B="/tmp/apps/$1.app/Contents/MacOS/ARGlasses"; }
for x in $1; do
  d=${x%@*}; k=1.5; N=""; [ "$d" != "$x" ] && k=${x#*@}; [ "$k" = 1.5 ] || N="-x$k"; make $d; : > seen/$d$N.log; echo "เริ่ม $d $(date +%T)"; find ~/Library ~/Documents -maxdepth 4 -name "trace*" -newer "$A" -print -delete 2>/dev/null
  long=17; [ $d = vrcycle ] && long=32; [ $d = vrwhand ] && long=32; [ $d = vrwpoke ] && long=75
  open -n -F -a "/tmp/apps/$d.app" --env DEMO=$d --env SCALE=$k --env LIMIT=$((long + 20)) --env EVERY=$([ $d = vrwhand ] && echo 7 || echo 0) --env DUMP="$PWD/seen/$d$N" -o "$PWD/seen/$d$N.log" --stderr "$PWD/seen/$d$N.log" & o=$!; sleep $long; kill $o 2>/dev/null
  screencapture -x seen/$d-screen.png & c=$!; sleep 4; kill $c 2>/dev/null
  if pgrep -x ARGlasses >/dev/null; then echo "$d ยังอยู่" >> seen/alive.txt; pkill -TERM -x ARGlasses; sleep 1; pkill -KILL -x ARGlasses; else echo "$d ปิดเอง" >> seen/alive.txt; fi
  send $d
done
if grep -q "ปิดเอง" seen/alive.txt; then
  d=$(grep "ปิดเอง" seen/alive.txt | head -1 | cut -d' ' -f1); echo "ดีบั๊ก $d"; make "$d-lldb"; DEMO=$d DUMP="$PWD/seen/lldb-$d" lldb --batch -o run -k "bt 40" -k "register read rax rdi rsi" -k quit "$B" > seen/lldb-$d.txt 2>&1 & q=$!; ( sleep 90; kill -9 $q 2>/dev/null; pkill -KILL -x ARGlasses ) & wait $q; send lldb
fi
for f in $(ls -t ~/Library/Logs/DiagnosticReports/ARGlasses* 2>/dev/null | head -2); do cp "$f" "seen/crash-$(basename "$f").txt"; done; send end; cat seen/alive.txt
