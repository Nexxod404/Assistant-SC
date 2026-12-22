$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
New-Item -ItemType Directory captures, avant, apres | Out-Null
$depot = $env:GITHUB_REPOSITORY
$racine = "$env:LOCALAPPDATA\AssistantSC"

function Capture($nom) {
    $r = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $b = [Drawing.Bitmap]::new($r.Width, $r.Height)
    [Drawing.Graphics]::FromImage($b).CopyFromScreen(0, 0, 0, 0, $b.Size)
    $b.Save("$pwd\captures\$nom.png")
}
function Fenetre {
    $p = Get-Process AssistantSC -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne 0 | Select-Object -First 1
    if ($p) { [Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle) }
}
function Textes { (Fenetre).FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name } | Where-Object { $_ } | Select-Object -Unique }
function Attendre($quoi, [scriptblock]$test, $secondes = 60) {
    for ($i = 0; $i -lt $secondes; $i++) { try { if (& $test) { Write-Host "OK : $quoi ($i s)"; return } } catch {}; Start-Sleep 1 }
    Capture 'echec'; Get-ChildItem $racine -Recurse -Filter *.log -ErrorAction SilentlyContinue | Get-Content -Tail 40
    throw "Échec : $quoi"
}
function Version { (Get-Item "$racine\current\AssistantSC.exe").VersionInfo.ProductVersion }

gh release download "v$env:ANCIENNE" -R $depot -p '*Setup.exe' -D avant
Start-Process avant\AssistantSC-win-Setup.exe '--silent' -Wait
Attendre 'installation' { Test-Path "$racine\current\AssistantSC.exe" }
if ((Version) -ne $env:ANCIENNE) { throw "Version installée : $(Version)" }
Get-Process AssistantSC -ErrorAction SilentlyContinue | Stop-Process -Force

$options = @{}
if ($env:NOUVELLE) {
    gh release download "v$env:NOUVELLE" -R $depot -p 'releases.win.json' -p '*.nupkg' -D apres
    $options.ArgumentList = '--source', "$pwd\apres"
}
Start-Process "$racine\current\AssistantSC.exe" @options
Attendre 'fenêtre ouverte' { Fenetre }
Attendre 'item finder affiché' { (Textes) -match 'Actualiser les prix' }
Start-Sleep 5; Capture '1-ouverture'

$champ = (Fenetre).FindFirst('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Rechercher un objet'))
$champ.SetFocus(); [Windows.Forms.SendKeys]::SendWait('quantum'); Start-Sleep 2
Attendre 'recherche' { (Textes) -match '^\d+ objets' } 10
Textes | Select-Object -First 40 | Write-Host
[Windows.Forms.SendKeys]::SendWait('{TAB}{TAB}{TAB}{TAB}{ENTER}'); Start-Sleep 5; Capture '2-recherche'

if ($env:NOUVELLE) {
    Attendre 'mise à jour proposée' { (Textes) -match "La version $env:NOUVELLE est disponible" }
    $b = (Fenetre).FindFirst('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Installer et redémarrer'))
    $b.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Attendre 'mise à jour installée' { (Version) -eq $env:NOUVELLE } 90
    Attendre 'appli relancée' { (Textes) -match "^Version $env:NOUVELLE" } 90
    Start-Sleep 5; Capture '3-apres-mise-a-jour'
} else {
    Attendre 'lecture de la page de téléchargement' { (Textes) -match "^Version $env:ANCIENNE, à jour" }
}
Write-Host 'Tout est bon.'
