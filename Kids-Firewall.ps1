# Kids-Firewall.ps1 : empêche les comptes des enfants de contourner le proxy (VPN, connexion directe)
#   Kids-Firewall.ps1 -Install -Account tim,ant   -> crée les règles et la tâche (PowerShell administrateur)
#   Kids-Firewall.ps1 -Uninstall                  -> supprime tout
#   Kids-Firewall.ps1                             -> applique l'état selon le réseau (tâche KidsFirewall, SYSTEM)
# Réseau WCDM : règles désactivées (accès direct). Tout autre réseau : seuls les ports du proxy sont permis.
param([switch]$Install, [switch]$Uninstall, [string[]]$Account)

$ErrorActionPreference = 'Stop'
$Groupe  = 'KidsFirewall'
$Tache   = 'KidsFirewall'
$Libre   = '*WCDM*'                                  # même règle que Switch-Proxy.ps1
$Dossier = Join-Path $env:ProgramFiles 'KidsFirewall'   # non modifiable par un compte standard
$Log     = Join-Path $Dossier 'kids-firewall.log'

# Vrai si le PC est sur WCDM et sur aucun autre réseau avec accès Internet
function Test-ReseauLibre {
    $profils = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)
    $wcdm    = @($profils | Where-Object { $_.Name -like $Libre })
    $autres  = @($profils | Where-Object { $_.Name -notlike $Libre -and
                 ("$($_.IPv4Connectivity)" -eq 'Internet' -or "$($_.IPv6Connectivity)" -eq 'Internet') })
    return ($wcdm.Count -gt 0 -and $autres.Count -eq 0)
}

function Update-Regles {
    $voulu  = if (Test-ReseauLibre) { 'False' } else { 'True' }
    $regles = @(Get-NetFirewallRule -Group $Groupe)
    if (-not ($regles | Where-Object { "$($_.Enabled)" -ne $voulu })) { return }
    if ($voulu -eq 'True') { Enable-NetFirewallRule -Group $Groupe } else { Disable-NetFirewallRule -Group $Groupe }
    $noms = (Get-NetConnectionProfile -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name) -join ', '
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  Réseau='$noms'  ->  blocage actif : $voulu" | Add-Content $Log
}

function Remove-Tout {
    Unregister-ScheduledTask -TaskName $Tache -Confirm:$false -ErrorAction SilentlyContinue
    Remove-NetFirewallRule -Group $Groupe -ErrorAction SilentlyContinue
}

if ($Uninstall) { Remove-Tout; 'KidsFirewall supprimé.'; return }
if (-not $Install) { Update-Regles; return }

# --- Installation ------------------------------------------------------------
if (-not $Account) { throw 'Indiquer les comptes : -Install -Account nom1,nom2 (liste : Get-LocalUser)' }
$sids = @($Account | ForEach-Object { (Get-LocalUser -Name $_).SID.Value })   # erreur si un compte n'existe pas
$admins = @()   # Get-LocalGroupMember échoue si le groupe contient un compte supprimé
try { $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' | ForEach-Object { $_.SID.Value }) }
catch { Write-Warning 'Vérifier à la main que ces comptes sont standard (pas administrateur).' }
if ($sids | Where-Object { $admins -contains $_ }) {
    Write-Warning 'Un de ces comptes est administrateur : il pourra tout désactiver. Le passer en compte standard.'
}
$qui = 'D:' + (($sids | ForEach-Object { "(A;;CC;;;$_)" }) -join '')

New-Item -ItemType Directory -Force $Dossier | Out-Null
$Cible = Join-Path $Dossier 'Kids-Firewall.ps1'
if ($PSCommandPath -ne $Cible) { Copy-Item $PSCommandPath $Cible -Force }

Remove-Tout
# TCP : seulement 3128 et 8443 (proxy). UDP : rien (le DNS passe par un service Windows, non concerné).
New-NetFirewallRule -DisplayName 'KidsFirewall TCP' -Group $Groupe -Direction Outbound -Action Block `
    -Protocol TCP -RemotePort '1-3127', '3129-8442', '8444-65535' -LocalUser $qui | Out-Null
New-NetFirewallRule -DisplayName 'KidsFirewall UDP' -Group $Groupe -Direction Outbound -Action Block `
    -Protocol UDP -LocalUser $qui | Out-Null

# Déclencheurs : réseau connecté (10000) ou déconnecté (10001), démarrage, et toutes les 5 minutes
$cls  = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
$tEvt = New-CimInstance -CimClass $cls -ClientOnly
$tEvt.Enabled = $true
$tEvt.Subscription = '<QueryList><Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"><Select Path="Microsoft-Windows-NetworkProfile/Operational">*[System[(EventID=10000 or EventID=10001)]]</Select></Query></QueryList>'
$tBoot = New-ScheduledTaskTrigger -AtStartup
$t5min = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5)
$action    = New-ScheduledTaskAction -Execute 'powershell.exe' `
             -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Cible`""
$principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Queue
Register-ScheduledTask -TaskName $Tache -Trigger $tEvt, $tBoot, $t5min -Action $action `
    -Principal $principal -Settings $settings -Force | Out-Null

Update-Regles
Get-NetFirewallRule -Group $Groupe | Select-Object DisplayName, Enabled, Action
