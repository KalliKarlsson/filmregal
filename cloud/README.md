# Cloud-Ablage: Filme von Jellyfin nach Google Drive

Legt Filme von deinem Jellyfin-Server vorübergehend in Google Drive ab, zum Beispiel für unterwegs. Gesteuert wird alles in Filmregal über die Qualle. Auf dem Windows-Rechner mit Jellyfin läuft dafür ein kleines Skript.

## Was du brauchst

- Jellyfin läuft direkt auf einem Windows-Rechner (nicht in Docker).
- **Google Drive für Desktop** ist dort installiert und angemeldet: <https://www.google.com/drive/download/>. Die Einstellung „Dateien streamen“ passt am besten.
- Auf dem Systemlaufwerk ist genug Platz, weil Google die Datei beim Hochladen zwischenspeichert (Größe des Films plus 5 GB Reserve).

## Einrichten

Alles auf dem Jellyfin-Rechner, mit dem Windows-Konto, in dem Google Drive angemeldet ist.

1. **Schlüssel anlegen:** In Jellyfin unter „Dashboard > API-Schlüssel“ einen neuen Schlüssel namens „Filmregal Cloud“ erstellen und kopieren. Er erlaubt vollen Zugriff auf Jellyfin, also nirgends sonst eintragen und nicht verschicken.
2. **Skript laden und starten:** „Windows PowerShell“ über das Startmenü öffnen (ohne Administratorrechte) und diese beiden Zeilen nacheinander eingeben:

   ```powershell
   Invoke-WebRequest -UseBasicParsing https://raw.githubusercontent.com/KalliKarlsson/filmregal/main/cloud/filmregal-cloud.ps1 -OutFile "$env:TEMP\filmregal-cloud.ps1"
   powershell -ExecutionPolicy Bypass -File "$env:TEMP\filmregal-cloud.ps1" -Einrichten
   ```

3. **Fragen beantworten:** Adresse von Jellyfin, Schlüssel (bleibt beim Eingeben verborgen, Einfügen mit Rechtsklick) und die Obergrenze in GB.
4. **In Filmregal einschalten:** „Mehr / Konten / Jellyfin“, Abschnitt „Cloud-Ablage“.

Das Skript startet danach bei jeder Anmeldung an Windows. Es läuft nur, solange der Rechner an ist und du angemeldet bist (gesperrt ist in Ordnung).

## Benutzen

- **Ablegen:** Beim Film auf die Qualle tippen, dann „In der Cloud speichern“. Er kommt in die Jellyfin-Sammlung „Für die Cloud“. Das Skript kopiert ihn innerhalb etwa einer Minute in den Drive-Ordner „Filmregal“ und legt ihn in die Sammlung „In der Cloud“. Das Hochladen selbst macht Google Drive, je nach Leitung dauert das.
- **Löschen:** Qualle, dann „Aus der Cloud löschen“. Nur die Kopie in Drive wird gelöscht.
- **Platz:** Gelöschte Dateien liegen bei Google noch bis zu 30 Tage im Papierkorb und belegen Speicher. Bei Bedarf dort leeren.
- **Abspielen:** In der Google-Drive-App, bei MKV-Dateien besser mit VLC.

## Wenn etwas nicht klappt

Das Protokoll liegt unter `%LOCALAPPDATA%\Filmregal\protokoll.txt`. Ein einzelner Durchgang mit Ausgabe, nachdem das Skript im Hintergrund beendet wurde:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Filmregal\filmregal-cloud.ps1" -Einmal
```

## Sicherheit

- Originale werden nur gelesen. Gelöscht werden ausschließlich Kopien, die das Skript selbst im Drive-Ordner „Filmregal“ angelegt hat.
- Der Schlüssel liegt verschlüsselt auf dem Rechner und ist nur mit deinem Windows-Konto lesbar. In Filmregal oder in diesem Repo steht er nicht.
- Ist eine Festplatte oder Google Drive nicht erreichbar, löscht das Skript nichts.

## Entfernen

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Filmregal\filmregal-cloud.ps1" -Entfernen
```

Danach den Schlüssel in Jellyfin löschen. Die Kopien in Drive bleiben liegen, bis du sie selbst löschst.
