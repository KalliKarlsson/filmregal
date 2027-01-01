<#
  Filmregal: Filme von Jellyfin vorübergehend in Google Drive ablegen.

  Läuft auf dem Windows-Rechner mit Jellyfin. Das Skript schaut jede Minute in zwei Sammlungen:
    "Für die Cloud"  Filme, die in den Drive-Ordner kopiert werden sollen
    "In der Cloud"   Filme, die dort liegen. Nimmst du einen heraus, wird die Kopie gelöscht.
  Das Hochladen übernimmt "Google Drive für Desktop". Deine Originale werden nur gelesen.

  -Einrichten   fragt die Angaben ab und startet das Skript bei jeder Anmeldung an Windows
  -Entfernen    beendet das Skript und löscht seine Einstellungen (Kopien in Drive bleiben liegen)
  -Einmal       ein einziger Durchgang mit Ausgabe, gut zum Testen
#>
param([switch]$Einrichten, [switch]$Entfernen, [switch]$Einmal)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Ordner = Join-Path $env:LOCALAPPDATA 'Filmregal'
$Einstellungen = Join-Path $Ordner 'einstellungen.json'
$Bestand = Join-Path $Ordner 'bestand.json'
$Protokoll = Join-Path $Ordner 'protokoll.txt'
$Wartend = 'Für die Cloud'
$Fertig = 'In der Cloud'
$Gemeldet = @{}

function Melde([string]$Text) {
  $zeile = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Text
  Write-Host $zeile
  if ((Test-Path -LiteralPath $Protokoll) -and (Get-Item -LiteralPath $Protokoll).Length -gt 1MB) { Move-Item -LiteralPath $Protokoll -Destination "$Protokoll.alt" -Force }
  Add-Content -LiteralPath $Protokoll -Value $zeile -Encoding UTF8
}
# Dieselbe Meldung nicht jede Minute wiederholen
function MeldeNeu([string]$Zu, [string]$Text) { if ($Gemeldet[$Zu] -ne $Text) { $Gemeldet[$Zu] = $Text; Melde $Text } }

function Klartext($Geheim) { (New-Object System.Management.Automation.PSCredential 'x', $Geheim).GetNetworkCredential().Password }

function Frage([string]$Methode, [string]$Pfad, $Werte = @{}) {
  $teile = foreach ($k in $Werte.Keys) { '{0}={1}' -f $k, [uri]::EscapeDataString([string]$Werte[$k]) }
  $adresse = $script:Server + $Pfad + $(if ($teile) { '?' + ($teile -join '&') } else { '' })
  Invoke-RestMethod -Method $Methode -Uri $adresse -Headers @{ Authorization = 'MediaBrowser Token="' + $script:Schluessel + '"' } -TimeoutSec 60 -UseBasicParsing
}
function LiesSammlungen {
  $d = Frage 'GET' '/Items' @{ userId = $script:Benutzer; recursive = 'true'; includeItemTypes = 'BoxSet'; limit = 5000 }
  @($d.Items)
}
function LiesTitel([string]$Id) {
  $d = Frage 'GET' '/Items' @{ userId = $script:Benutzer; parentId = $Id; fields = 'Path'; limit = 5000 }
  @($d.Items)
}
function Lege([string]$Sammlung, [string]$Titel) { [void](Frage 'POST' "/Collections/$Sammlung/Items" @{ ids = $Titel }) }
function Nimm([string]$Sammlung, [string]$Titel) { [void](Frage 'DELETE' "/Collections/$Sammlung/Items" @{ ids = $Titel }) }

function LiesBestand {
  if (-not (Test-Path -LiteralPath $Bestand)) { return }
  $l = ConvertFrom-Json (Get-Content -LiteralPath $Bestand -Raw -Encoding UTF8)
  foreach ($x in $l) { $x }
}
function SchreibBestand($Liste) {
  $neu = "$Bestand.neu"
  ConvertTo-Json -InputObject @($Liste) -Depth 4 | Set-Content -LiteralPath $neu -Encoding UTF8
  Move-Item -LiteralPath $neu -Destination $Bestand -Force
}
# Gelöscht wird nur, was das Skript selbst angelegt hat und was direkt im Zielordner liegt
function LoescheKopie($Eintrag) {
  $datei = Join-Path $script:Ziel ([IO.Path]::GetFileName($Eintrag.Datei))
  if (Test-Path -LiteralPath $datei -PathType Leaf) { Remove-Item -LiteralPath $datei -Force }
}
function Dateiname($Titel, $Bekannt) {
  $name = [string]$Titel.Name
  foreach ($z in '<>:"/\|?*'.ToCharArray()) { $name = $name.Replace([string]$z, ' ') }
  $name = ($name -replace '[\x00-\x1f]', ' ' -replace '\s+', ' ').Trim(' .'.ToCharArray())
  if ($name.Length -gt 120) { $name = $name.Substring(0, 120).Trim() }
  if (-not $name) { $name = 'Film' }
  if ($Titel.ProductionYear) { $name += " ($($Titel.ProductionYear))" }
  $endung = [IO.Path]::GetExtension($Titel.Path)
  if (@($Bekannt | Where-Object { $_.Id -ne $Titel.Id -and $_.Datei -eq ($name + $endung) }).Count) { $name += ' ' + ([string]$Titel.Id).Substring(0, [Math]::Min(6, ([string]$Titel.Id).Length)) }
  $name + $endung
}

function Lade {
  $e = ConvertFrom-Json (Get-Content -LiteralPath $Einstellungen -Raw -Encoding UTF8)
  $script:Server = $e.Server; $script:Ziel = $e.Ziel; $script:MaxGB = [double]$e.MaxGB
  $script:Schluessel = Klartext (ConvertTo-SecureString $e.Schluessel)
  $script:Benutzer = ''
}
function FindeBenutzer {
  # Ein Schlüssel gehört zu keinem Benutzer, zum Lesen der Sammlungen braucht Jellyfin aber einen
  $alle = Frage 'GET' '/Users'
  $admin = @($alle | Where-Object { $_.Policy.IsAdministrator -and -not $_.Policy.IsDisabled })
  if (-not $admin.Count) { throw 'In Jellyfin wurde kein Administrator gefunden.' }
  $script:Benutzer = $admin[0].Id
}

function Durchgang {
  if (-not $script:Benutzer) { FindeBenutzer }
  $wurzel = Split-Path $script:Ziel -Parent
  if (-not (Test-Path -LiteralPath $wurzel)) { MeldeNeu 'ziel' "Der Drive-Ordner $wurzel ist nicht erreichbar. Läuft Google Drive?"; return }
  $Gemeldet.Remove('ziel')
  if (-not (Test-Path -LiteralPath $script:Ziel)) { [void](New-Item -ItemType Directory -Path $script:Ziel) }

  $alle = LiesSammlungen
  $warte = $alle | Where-Object { $_.Name -eq $Wartend } | Select-Object -First 1
  $in = $alle | Where-Object { $_.Name -eq $Fertig } | Select-Object -First 1
  $liste = @(LiesBestand)
  if (-not $warte) { $warte = Frage 'POST' '/Collections' @{ name = $Wartend } }
  if (-not $in) {
    # Fehlt die ganze Sammlung, war das keine Entscheidung für einzelne Filme: neu anlegen und füllen
    $in = Frage 'POST' '/Collections' @{ name = $Fertig }
    foreach ($x in $liste) { if ($x.Fertig) { try { Lege $in.Id $x.Id } catch { MeldeNeu $x.Id "$($x.Name): $($_.Exception.Message)" } } }
  }
  $wartende = @(LiesTitel $warte.Id)
  $fertige = @(LiesTitel $in.Id)

  # 1. Kopien löschen, deren Film aus den Sammlungen genommen wurde
  foreach ($x in @($liste)) {
    if (@($wartende + $fertige | Where-Object { $_.Id -eq $x.Id }).Count) { continue }
    if (-not (Test-Path -LiteralPath $x.Original)) {
      # Jellyfin leert Sammlungen, wenn eine Festplatte fehlt. Dann lieber nichts löschen.
      MeldeNeu $x.Id "$($x.Name): Original gerade nicht erreichbar, die Kopie bleibt vorerst in Drive."
      continue
    }
    LoescheKopie $x
    $liste = @($liste | Where-Object { $_.Id -ne $x.Id }); SchreibBestand $liste
    Melde "$($x.Name): aus Drive gelöscht."
  }

  # 2. Neue Filme kopieren
  foreach ($t in $wartende) {
    $x = $liste | Where-Object { $_.Id -eq $t.Id } | Select-Object -First 1
    if ($x -and $x.Fertig -and (Test-Path -LiteralPath (Join-Path $script:Ziel $x.Datei))) { Lege $in.Id $t.Id; Nimm $warte.Id $t.Id; continue }
    if ($t.Type -ne 'Movie') { MeldeNeu $t.Id "$($t.Name): übersprungen, es werden nur Filme kopiert."; continue }
    if (-not $t.Path -or -not (Test-Path -LiteralPath $t.Path -PathType Leaf)) { MeldeNeu $t.Id "$($t.Name): Datei nicht erreichbar oder keine einzelne Datei ($($t.Path))."; continue }
    $groesse = (Get-Item -LiteralPath $t.Path).Length
    $belegt = 0; foreach ($y in $liste) { if ($y.Id -ne $t.Id) { $belegt += $y.Bytes } }
    if ($belegt + $groesse -gt $script:MaxGB * 1GB) { MeldeNeu $t.Id ('{0}: wartet, mit {1:N1} GB wäre die Grenze von {2} GB überschritten.' -f $t.Name, ($groesse / 1GB), $script:MaxGB); continue }
    $frei = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Ordner))).AvailableFreeSpace
    if ($groesse + 5GB -gt $frei) { MeldeNeu $t.Id "$($t.Name): wartet, auf dem Systemlaufwerk ist zu wenig Platz für den Zwischenspeicher von Google Drive."; continue }
    $name = Dateiname $t $liste
    $x = [pscustomobject]@{ Id = $t.Id; Name = $t.Name; Datei = $name; Original = $t.Path; Bytes = $groesse; Fertig = $false }
    # Zuerst vermerken: Bricht das Kopieren ab, ist die halbe Datei bekannt und wird ersetzt oder gelöscht
    $liste = @($liste | Where-Object { $_.Id -ne $t.Id }) + $x; SchreibBestand $liste
    Melde ('{0}: wird kopiert ({1:N1} GB).' -f $t.Name, ($groesse / 1GB))
    try { Copy-Item -LiteralPath $t.Path -Destination (Join-Path $script:Ziel $name) -Force }
    catch { MeldeNeu $t.Id "$($t.Name): Kopieren fehlgeschlagen. $($_.Exception.Message)"; try { LoescheKopie $x } catch { }; continue }
    $x.Fertig = $true; SchreibBestand $liste
    # Inzwischen abgebrochen? Dann räumt der nächste Durchgang die Kopie weg
    if (-not @(LiesTitel $warte.Id | Where-Object { $_.Id -eq $t.Id }).Count) { continue }
    Lege $in.Id $t.Id; Nimm $warte.Id $t.Id; $Gemeldet.Remove([string]$t.Id)
    Melde "$($t.Name): liegt im Drive-Ordner, Google lädt jetzt hoch."
  }
}

function FindeDrive {
  $orte = @()
  foreach ($l in [IO.DriveInfo]::GetDrives()) { foreach ($n in 'Meine Ablage', 'My Drive') { $orte += Join-Path $l.Name $n } }
  foreach ($n in 'Meine Ablage', 'My Drive') { $orte += Join-Path $HOME $n }
  foreach ($o in $orte) { if (Test-Path -LiteralPath $o -PathType Container -ErrorAction SilentlyContinue) { return $o } }
}
function Autostart { Join-Path ([Environment]::GetFolderPath('Startup')) 'Filmregal Cloud.lnk' }
function Beende {
  if ($env:OS -ne 'Windows_NT') { return }
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*Filmregal\filmregal-cloud.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

if ($Entfernen) {
  Beende
  if ($env:OS -eq 'Windows_NT' -and (Test-Path -LiteralPath (Autostart))) { Remove-Item -LiteralPath (Autostart) }
  if (Test-Path -LiteralPath $Ordner) { Remove-Item -LiteralPath $Ordner -Recurse -Force }
  Write-Host 'Entfernt. Die Kopien in Google Drive und die beiden Sammlungen in Jellyfin sind noch da.'
  return
}

if ($Einrichten) {
  [void](New-Item -ItemType Directory -Force -Path $Ordner)
  Write-Host "`nFilmregal: Cloud-Ablage einrichten`n"
  $drive = FindeDrive
  if ($drive) { Write-Host "Google Drive gefunden: $drive" }
  else { $drive = (Read-Host 'Google Drive nicht gefunden. Pfad zu "Meine Ablage" (z. B. G:\Meine Ablage)').Trim().Trim('"') }
  if (-not $drive -or -not (Test-Path -LiteralPath $drive -PathType Container)) { Write-Host 'Diesen Ordner gibt es nicht. Ist Google Drive für Desktop installiert und angemeldet?'; exit 1 }
  $s = (Read-Host 'Adresse von Jellyfin auf diesem Rechner (Enter für http://localhost:8096)').Trim().TrimEnd('/')
  if (-not $s) { $s = 'http://localhost:8096' }
  if ($s -notmatch '^https?://') { $s = "http://$s" }
  $k = Read-Host 'API-Schlüssel aus Jellyfin (bleibt beim Eingeben verborgen)' -AsSecureString
  $g = (Read-Host 'Wie viele GB darf die Ablage höchstens belegen? (Enter für 60)').Trim()
  $max = 60; if ($g -match '^\d+$' -and [int]$g -gt 0) { $max = [int]$g }
  $script:Server = $s; $script:Schluessel = (Klartext $k).Trim()
  try { FindeBenutzer } catch { Write-Host "Jellyfin hat nicht geantwortet oder den Schlüssel abgelehnt: $($_.Exception.Message)"; exit 1 }
  # Der Schlüssel wird verschlüsselt abgelegt, lesbar nur für dieses Windows-Konto
  [pscustomobject]@{ Server = $s; Schluessel = (ConvertFrom-SecureString (ConvertTo-SecureString $script:Schluessel -AsPlainText -Force)); Ziel = (Join-Path $drive 'Filmregal'); MaxGB = $max } | ConvertTo-Json | Set-Content -LiteralPath $Einstellungen -Encoding UTF8
  Beende
  $ziel = Join-Path $Ordner 'filmregal-cloud.ps1'
  if ($PSCommandPath -ne $ziel) { Copy-Item -LiteralPath $PSCommandPath -Destination $ziel -Force }
  Lade; Durchgang
  if ($env:OS -eq 'Windows_NT') {
    $v = (New-Object -ComObject WScript.Shell).CreateShortcut((Autostart))
    $v.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $v.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $ziel + '"'; $v.WindowStyle = 7; $v.Save()
    Start-Process -FilePath $v.TargetPath -ArgumentList $v.Arguments -WindowStyle Hidden
  }
  Write-Host "`nFertig. Das Skript läuft jetzt im Hintergrund und startet bei jeder Anmeldung an Windows."
  Write-Host "Protokoll: $Protokoll"
  return
}

if (-not (Test-Path -LiteralPath $Einstellungen)) { Write-Host 'Noch nicht eingerichtet. Starte das Skript mit -Einrichten.'; exit 1 }
$sperre = New-Object System.Threading.Mutex($false, 'FilmregalCloud')
try { $frei = $sperre.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $frei = $true }
if (-not $frei) { Write-Host 'Das Skript läuft schon.'; exit 0 }
Lade
do {
  try { Durchgang; $Gemeldet.Remove('fehler') } catch { MeldeNeu 'fehler' "Durchgang abgebrochen: $($_.Exception.Message)" }
  if (-not $Einmal) { Start-Sleep -Seconds 60 }
} while (-not $Einmal)
