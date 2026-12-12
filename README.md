# Komandor

Dwupanelowy menedżer plików na macOS, w duchu Total Commandera. Swift, SwiftUI + AppKit, bez zależności, macOS 15+.

## Klawisze

| | | | |
|---|---|---|---|
| F1 Pomoc | F2 Zmień nazwę | F3 Podgląd | F4 Edytuj |
| F5 Kopiuj | F6 Przenieś | F7 Nowy folder | F8 Usuń (⇧F8 trwale) |
| F9 Porównaj panele | F10 Szukaj | F11 Ukryte pliki | F12 Odśwież |

Bez trzymania fn: ⌘1–⌘0 zamiast F1–F10, ⌘⇧. zamiast F11, ⌘R zamiast F12.
Tab zmienia panel, Enter otwiera, Backspace idzie wyżej, spacja pokazuje podgląd.

## Zasady kopiowania

1. Folder zawsze jest scalany. Pliki obecne tylko w miejscu docelowym nigdy nie są ruszane.
2. Najpierw powstaje plan (tylko odczyt), potem wybór: tylko nowsze, tylko brakujące, obie wersje, zastąp wszystkie.
3. „Nowszy” znaczy: data modyfikacji późniejsza o ponad 2 s (taką dokładność ma exFAT). Pliki o tej samej dacie i innym rozmiarze są pomijane i pokazywane w planie.
4. Nowy plik powstaje pod nazwą tymczasową (`.komandor-…`) i dopiero kompletny zajmuje miejsce starego.
5. Zastąpione wersje trafiają do Kosza (można to wyłączyć).
6. Plik docelowy zmieniony po zrobieniu planu nie jest zastępowany.
7. Przy przenoszeniu na inny dysk oryginał znika dopiero po porównaniu zawartości bajt po bajcie.
8. Pakiety (aplikacje, biblioteki zdjęć) są zastępowane tylko w całości i tylko z użyciem Kosza.
9. `.DS_Store` jest pomijany.

## Praca z kodem

- `Core/` – plan i silnik kopiowania, języki; `App/` – interfejs; `Tests/` – testy (tworzą małe obrazy dysków exFAT, FAT32, HFS+, APFS).
- `tools/test.sh` – budowanie i testy, `tools/rundemo.sh` – uruchomienie na przykładowych folderach.
- Teksty zmieniaj w `tools/make_strings.py`, a kolory i ikonę w `tools/make_assets.swift`, po czym uruchom te skrypty.
