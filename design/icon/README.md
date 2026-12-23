# App-Symbol

**Idee:** Lernkarten sind Blätter, die man umdreht (*verso* = Rückseite). Hinten ein beschriebenes
Papier-Kärtchen (Vorderseite, Frage), davor das umgedrehte Glas-Kärtchen (Rückseite, Antwort) mit goldener
Akzentkante als Dicke der Karte. Untergrund: Verlauf Violett → Indigo (Akzentfarbe der App).

| Datei | Ebene in `Verso/Verso.icon` |
|---|---|
| Füllung (in `icon.json`) | Verlauf `#9463F5` → `#402BA8` |
| `2_paper.svg` | Gruppe „Blatt“ – Papier-Kärtchen mit drei Schriftzeilen, −9° |
| `3_glass_card.svg` | Gruppe „Glaskarte“ – Glas (Liquid Glass an, Transluzenz 0,45), +6° |
| `4_edge.svg` | Gruppe „Akzentkante“ – goldene Kante unter dem Glas-Kärtchen |
| `preview_light.png`, `preview_dark.png`, `preview_tinted.png`, `preview_tinted_dark.png` | Vorschau hell, dunkel, getönt |

Alle Ebenen sind 1024 × 1024 und in Icon Composer um 6 % vergrößert. Die Vektor-Version für die Oberfläche
(`VersoBrandIcon` in `DesignSystem.swift`) zeichnet dieselbe Geometrie.

`scripts/make_icons.sh` rendert mit Apples `ictool` (aus Icon Composer) die Vorschauen und alle Größen von
`AppIcon.appiconset`. Das Target nutzt `Verso.icon` (`ASSETCATALOG_COMPILER_APPICON_NAME = Verso`).
