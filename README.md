# Kiezschatten Engine

Ein Swift-Paket, das zu Fuß gehende Menschen auf der schattigen (oder im Winter der sonnigen) Straßenseite führt. Es berechnet aus Datum und Ort den Sonnenstand, aus OpenStreetMap-Daten die Gebäude und Bäume, baut daraus ein Netz aus linken und rechten Gehwegen und sucht darauf eine Route mit möglichst viel Schatten bei begrenztem Umweg.

Dies ist der offene Rechen-Kern der iOS-App „Kiezschatten“. App, Oberfläche, Stadt-Pakete und Crowd-Daten sind nicht Teil dieses Repos.

Stand: 19.11.2026 (Engine-Kern). Die App entwickelt sich weiter; neue Teile der Engine kommen nach und nach hierher.

## Was drin ist

| Datei | Aufgabe |
|---|---|
| `Sun.swift` | Sonnenstand (Richtung, Höhe), Schattenlänge und -richtung |
| `Geo.swift` | Koordinaten, Meter-Projektion, kleine Geometrie (Punkt im Polygon, Schnitte) |
| `OSM.swift` | OSM-Daten lesen: Gebäude mit Höhe, Bäume, Wälder, Wege |
| `Network.swift` | Gehweg-Graph: Fahrbahnen werden zu linkem und rechtem Gehweg, Querungen erkannt |
| `Shadow.swift` | Liegt ein Punkt im Schatten? Schattenanteil je Gehweg-Stück, Laub nach Jahreszeit |
| `Router.swift` | Routensuche (Dijkstra) mit Sonnen-Strafe α und Wahl der Route innerhalb der Umweg-Grenze |
| `SafeCrossing.swift` | Querungsarten (Ampel, Zebrastreifen …) und ihre Strafen |
| `StepFree.swift` | Treppen, Aufzüge, Steigung je Mobilitäts-Profil |
| `Crowd.swift` | Korrektur des Schattens durch Meldungen von Nutzer:innen (nur die Rechenregel, keine Daten) |

## Ausprobieren

```bash
swift test -c release
```

## Wie der Code entsteht

Der Code entsteht überwiegend mit KI-Hilfe (Claude Code von Anthropic). Idee, Konzept, Tests auf dem iPhone und die Entscheidungen kommen von Jakob Schmitt.

Der Ansatz folgt der Forschungsarbeit CoolWalks (Wolf, Vierø, Szell; MIT-Lizenz). Daraus wurde kein Code kopiert. Details in `NOTICE`.

## Lizenz und Daten

- Code: GNU Affero General Public License v3.0 (AGPL-3.0), siehe `LICENSE`.
- Kartendaten: OpenStreetMap, © OpenStreetMap-Mitwirkende, ODbL 1.0. Das Repo enthält keine OSM-Daten; die Tests nutzen kleine erfundene Szenen.
- Die Marke „Kiezschatten“ und die Crowd-Daten sind nicht Teil der Lizenz.
- Für eine Nutzung außerhalb der AGPL-3.0 (etwa in geschlossener Software) bitte anfragen.
