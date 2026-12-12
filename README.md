# Dwupanel

Klasyczny, dwupanelowy menedżer plików na macOS. Najważniejsze jest w nim bezpieczne kopiowanie całych folderów: dogrywa brakujące pliki, zastępuje tylko nowszymi i niczego nie kasuje. Swift, SwiftUI + AppKit, bez zewnętrznych zależności, macOS 15+. Bez reklam, kont i zbierania danych. Po polsku, angielsku i niemiecku.

## Klawisze

| | | | |
|---|---|---|---|
| F1 Pomoc | F2 Zmień nazwę | F3 Podgląd | F4 Edytuj |
| F5 Kopiuj | F6 Przenieś | F7 Nowy folder | F8 Usuń (⇧F8 trwale) |
| F9 Porównaj panele | F10 Szukaj | F11 Ukryte pliki | F12 Odśwież |

Bez trzymania fn: ⌘1–⌘0 zamiast F1–F10, ⌘⇧. zamiast F11, ⌘R zamiast F12.

- **Spacja** zaznacza plik lub folder i liczy rozmiar folderu. ⇧↓ i ⇧↑ zaznaczają kolejne, ⌘-klik pojedyncze, ⇧-klik zakres, ⌘+ i ⌘- według wzorca (`*.jpg;*.heic|*kopia*`).
- Tab zmienia panel, Enter otwiera (także archiwum), Backspace idzie wyżej.
- ⌥F5 pakuje, ⌥F9 rozpakowuje, ⌥F1 i ⌥F2 wybierają dysk, ⌃M zmienia wiele nazw, ⌘K łączy z dyskiem sieciowym. Pełna lista jest pod F1.

## Funkcje

- **Dyski:** pasek z dyskami wewnętrznymi, USB, kartami pamięci i sieciowymi, łączenie z serwerem, wysuwanie.
- **Archiwa:** pakowanie do ZIP (także z hasłem AES-256), 7z, tar.gz i tar.xz; otwieranie jak folderów i rozpakowywanie ZIP, 7z, RAR, TAR, ISO, CAB, LHA i innych obsługiwanych przez systemową bibliotekę libarchive; sprawdzanie archiwum.
- **Porównywanie:** synchronizacja folderów w obie strony bez usuwania, porównanie zawartości plików, sumy kontrolne SHA-256, SHA-1, MD5 i SFV.
- **Porządki:** zmiana wielu nazw naraz, szukanie po nazwie, treści, rozmiarze i dacie, duplikaty, dzielenie i łączenie plików, właściwości i uprawnienia.
- **Wygoda:** karty, ulubione, filtr listy, miniatury, podgląd w drugim panelu, lista wszystkich plików z podfolderów, praca w tle z paskiem postępu, wstrzymaniem i pozostałym czasem.

Nie ma: klienta FTP, wtyczek, kodowania UUE/MIME i zmieniania plików wewnątrz archiwum.

## Zasady kopiowania

1. Folder zawsze jest scalany. Pliki obecne tylko w miejscu docelowym nigdy nie są ruszane.
2. Najpierw powstaje plan (tylko odczyt), potem wybór: tylko nowsze, tylko brakujące, obie wersje, zastąp wszystkie.
3. „Nowszy” znaczy: data modyfikacji późniejsza o ponad 2 s (taką dokładność ma exFAT). Pliki o tej samej dacie i innym rozmiarze są pomijane i pokazywane w planie.
4. Nowy plik powstaje pod nazwą tymczasową (`.dwupanel-…`) i dopiero kompletny zajmuje miejsce starego.
5. Zastąpione wersje trafiają do Kosza, a na dysku bez Kosza (zwykle sieciowym) do folderu „Dwupanel – poprzednie wersje” z datą operacji. Można to wyłączyć.
6. Plik docelowy zmieniony po zrobieniu planu nie jest zastępowany.
7. Przy przenoszeniu na inny dysk oryginał znika dopiero po porównaniu zawartości bajt po bajcie.
8. Pakiety (aplikacje, biblioteki zdjęć) są zastępowane tylko w całości i tylko z użyciem Kosza.
9. `.DS_Store` jest pomijany.

## Praca z kodem

- `Core/` – plan i silnik kopiowania, archiwa, narzędzia, języki; `App/` – interfejs; `Tests/` – testy (tworzą małe obrazy dysków exFAT, FAT32, HFS+, APFS).
- `tools/test.sh` – budowanie i testy, `tools/rundemo.sh` – uruchomienie na przykładowych folderach.
- Teksty zmieniaj w `tools/make_strings.py`, a kolory i ikonę w `tools/make_assets.swift`, po czym uruchom te skrypty.

## Licencja

[MIT](LICENSE)
