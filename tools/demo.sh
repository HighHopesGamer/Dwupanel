#!/bin/sh
# Tworzy przykładowe foldery „Galeria” i „Dysk” w podanym katalogu, do prób.
set -e
D="$1"; mkdir -p "$D/Galeria/2026/Styczeń" "$D/Galeria/2026/Luty" "$D/Galeria/2026/Marzec" "$D/Galeria/2025" "$D/Dysk/2026/Styczeń" "$D/Dysk/2026/Luty" "$D/Dysk/2026/Grudzień"
f() { head -c "$3" /dev/urandom > "$D/$1"; touch -t "$2" "$D/$1"; }
for i in 1 2 3 4 5 6; do f "Galeria/2026/Styczeń/IMG_000$i.jpg" 202601150900 90000; done
cp -p "$D/Galeria/2026/Styczeń/"IMG_000[1-4].jpg "$D/Dysk/2026/Styczeń/"
f "Galeria/2026/Styczeń/IMG_0004.jpg" 202602010800 95000
for i in 1 2 3; do f "Galeria/2026/Marzec/IMG_020$i.jpg" 202603100900 120000; done
f "Galeria/2026/Luty/IMG_0101.jpg" 202602100900 80000
f "Dysk/2026/Luty/IMG_0101.jpg" 202602150900 81000
f "Dysk/2026/Grudzień/tylko na dysku.jpg" 202512240900 50000
f "Galeria/2025/wakacje.jpg" 202507010900 70000
echo "Notatka" > "$D/Galeria/notatki.txt"
