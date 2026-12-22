$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
New-Item -ItemType Directory captures | Out-Null
# La mise à jour d'essai (dossier « essai ») est facultative : sans elle, on vérifie seulement la page de téléchargement.
$ancienne = (Get-Content fichiers\publication\releases.win.json | ConvertFrom-Json).Assets[0].Version
$nouvelle = if (Test-Path fichiers\essai) { (Get-Content fichiers\essai\releases.win.json | ConvertFrom-Json).Assets[0].Version }
$racine = "$env:LOCALAPPDATA\AssistantSC"

function Capture($nom) {
    $r = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $b = [Drawing.Bitmap]::new($r.Width, $r.Height)
    [Drawing.Graphics]::FromImage($b).CopyFromScreen(0, 0, 0, 0, $b.Size)
    # Aussi dans le journal, en petit, pour pouvoir la relire sans télécharger d'archive.
    $petit = [Drawing.Bitmap]::new($b, [Drawing.Size]::new(1000, 1000 * $b.Height / $b.Width))
    $b.Save("$pwd\captures\$nom.png")
    $m = [IO.MemoryStream]::new(); $petit.Save($m, [Drawing.Imaging.ImageFormat]::Jpeg)
    Write-Host "IMAGE $nom $([Convert]::ToBase64String($m.ToArray()))"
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

Start-Process fichiers\publication\AssistantSC-win-Setup.exe '--silent' -Wait
Attendre 'installation' { Test-Path "$racine\current\AssistantSC.exe" }
if ((Version) -ne $ancienne) { throw "Version installée : $(Version)" }
Get-Process AssistantSC -ErrorAction SilentlyContinue | Stop-Process -Force

$options = @{}
if ($nouvelle) {
    $options.ArgumentList = '--source', "$pwd\fichiers\essai"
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

$b = (Fenetre).FindFirst('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Actualiser les prix'))
$b.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
Attendre 'prix actualisés' { $b.Current.IsEnabled -and -not ((Textes) -match 'Téléchargement des prix') }
if ((Textes) -match 'Actualisation impossible') { throw 'Les prix ne se téléchargent pas.' }

# Les autres onglets : chacun est ouvert, puis on cherche le texte attendu (liste dans fichiers\onglets.json).
function Element($nom) { (Fenetre).FindFirst('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $nom)) }
# Une étiquette porte souvent le même nom que son champ : on prend celui qui accepte la saisie.
function Champ($nom) {
    (Fenetre).FindAll('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $nom)) |
        Where-Object { $_.Current.IsKeyboardFocusable -and -not $_.Current.IsOffscreen } | Select-Object -First 1
}
function DeType($type, $nom) {
    (Fenetre).FindAll('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $nom)) |
        Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::$type -and -not $_.Current.IsOffscreen } | Select-Object -First 1
}
$n = 3
foreach ($o in (Get-Content fichiers\onglets.json -Raw -Encoding utf8 | ConvertFrom-Json)) {
    (Element $o.onglet).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    if ($o.sousOnglet) { (DeType RadioButton $o.sousOnglet).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select() }
    if ($o.champ) {
        Attendre "$($o.onglet) : champ" { Champ $o.champ } 30
        (Champ $o.champ).SetFocus(); Start-Sleep 1; [Windows.Forms.SendKeys]::SendWait($o.saisie)
    }
    if ($o.clic) {
        Attendre "$($o.onglet) : bouton $($o.clic)" { DeType Button $o.clic } 30
        # Un bouton à deux états (aria-pressed) se bascule au lieu de s'activer.
        $b = DeType Button $o.clic; $motif = $null
        if ($b.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern, [ref]$motif)) { $motif.Invoke() }
        else { $b.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle() }
    }
    Attendre "$($o.onglet) : $($o.attendu)" { (Textes) -match $o.attendu } 30
    Start-Sleep 3; Capture "$n-$($o.onglet -replace '\W', '-')"; $n++
}

# Le lien Loot Verse : il copie le nom de l'objet et s'ouvre dans le navigateur du PC. En dernier, car le navigateur passe devant.
(Element 'Item finder').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select(); Start-Sleep 1
(Champ 'Rechercher un objet').SetFocus(); [Windows.Forms.SendKeys]::SendWait('^aoverlord helmet gilded'); Start-Sleep 2
[Windows.Forms.SendKeys]::SendWait('{TAB}{TAB}{TAB}{TAB}{ENTER}')
Attendre 'objet en loot' { DeType Hyperlink 'Chercher la zone sur Loot Verse' } 15
Start-Sleep 2; Capture "$n-loot"
Set-Clipboard 'vide'
$avant = @(Get-Process msedge, chrome, firefox -ErrorAction SilentlyContinue).Count
(DeType Hyperlink 'Chercher la zone sur Loot Verse').SetFocus(); Start-Sleep 1; [Windows.Forms.SendKeys]::SendWait('{ENTER}')
Attendre 'lien ouvert dans le navigateur' { @(Get-Process msedge, chrome, firefox -ErrorAction SilentlyContinue).Count -gt $avant } 20
Attendre 'nom copié' { (Get-Clipboard) -eq 'Overlord Helmet Gilded' } 10
Start-Sleep 4; Capture "$($n + 1)-navigateur"

if ($nouvelle) {
    Attendre 'mise à jour proposée' { (Textes) -match "La version $nouvelle est disponible" }
    $b = (Fenetre).FindFirst('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Installer et redémarrer'))
    $b.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Attendre 'mise à jour installée' { (Version) -eq $nouvelle } 90
    Attendre 'appli relancée' { (Textes) -match "^Version $nouvelle" } 90
    Start-Sleep 5; Capture '9-apres-mise-a-jour'
} else {
    Attendre 'lecture de la page de téléchargement' { (Textes) -match "^Version $ancienne, à jour" }
}
Write-Host 'Tout est bon.'
