# Switch-Proxy.ps1 : choisit le proxy selon le réseau Wi-Fi
#   Switch-Proxy.ps1          -> applique le proxy du réseau actuel (tâche ProxySwitch)
#   Switch-Proxy.ps1 -Check   -> surveille en continu et alerte les parents (tâche ProxyWatchdog, relancée
#                                toutes les 5 min si elle a été arrêtée) : proxy modifié, tâche désactivée, VPN
#   Switch-Proxy.ps1 -Update  -> installe tout de suite la dernière version de GitHub (sinon : automatique, toutes les heures)
#   Switch-Proxy.ps1 -Test    -> envoie une alerte de test et affiche le résultat
# N'utilise pas netsh : fonctionne sans la localisation et sans droits admin
param([switch]$Check, [switch]$Test, [switch]$Update)

# Nom qui suit le serveur en service (CNAME chez OVH) : changer de serveur = changer le DNS, pas ce script
$ProxyDefaut = 'kids-proxy.flox-arts.net:8443'
# Seulement pour les alertes et la mise à jour, si $ProxyDefaut ne répond pas ; jamais mis dans Windows
$ProxySecours = 'nk-h2k4g2.flox-arts.net:8443'
$ProxyBypass = '<local>'
$RegPath     = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$Log         = Join-Path $PSScriptRoot 'switch-proxy.log'
$Etat        = Join-Path $PSScriptRoot 'expected.json'
$NtfyFile    = Join-Path $PSScriptRoot 'ntfy-topic.txt'   # topic ntfy, hors du dépôt
$Attente     = Join-Path $PSScriptRoot 'alertes-en-attente.txt'   # alertes pas encore envoyées
$MajFile     = Join-Path $PSScriptRoot 'derniere-maj.txt'         # dernière vérification de version réussie
# api.github.com : le proxy le laisse passer sans identifiant (pas raw.githubusercontent.com)
$MajUrl      = 'https://api.github.com/repos/fmonthel/blocked-domain/contents/Switch-Proxy.ps1?ref=main'
$JourFile    = Join-Path $PSScriptRoot 'dernier-jour.txt'         # date du dernier message « surveillance active »

function Write-Log($Message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Message" | Add-Content $Log
}

# Prévient Windows que les réglages ont changé
function Update-WinInet {
    if (-not ('Win.WinInet' -as [type])) {
        Add-Type -Namespace Win -Name WinInet -MemberDefinition '[DllImport("wininet.dll")] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);'
    }
    [Win.WinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null   # SETTINGS_CHANGED
    [Win.WinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null   # REFRESH
}

# Écrit un état complet dans le registre (une valeur vide est supprimée)
function Set-ProxyState($State) {
    Set-ItemProperty $RegPath -Name ProxyEnable -Value ([int]$State.ProxyEnable) -Type DWord
    foreach ($nom in 'ProxyServer', 'ProxyOverride', 'AutoConfigURL') {
        if ($State.$nom) {
            Set-ItemProperty $RegPath -Name $nom -Value $State.$nom
        } else {
            Remove-ItemProperty $RegPath -Name $nom -ErrorAction SilentlyContinue
        }
    }
    Update-WinInet
}

# Différences entre l'état attendu et le registre (vide si tout est conforme)
function Compare-ProxyState {
    $attendu = Get-Content $Etat -Raw | ConvertFrom-Json
    $reel    = Get-ItemProperty $RegPath
    $diff    = @()
    if ([int]$reel.ProxyEnable -ne [int]$attendu.ProxyEnable) {
        $diff += "ProxyEnable=$([int]$reel.ProxyEnable) (attendu $($attendu.ProxyEnable))"
    }
    if ($attendu.ProxyEnable -eq 1) {
        foreach ($nom in 'ProxyServer', 'ProxyOverride') {
            if ([string]$reel.$nom -ne [string]$attendu.$nom) {
                $diff += "$nom='$($reel.$nom)' (attendu '$($attendu.$nom)')"
            }
        }
    }
    # Un script PAC passe avant le proxy manuel : il ne doit jamais être défini
    if ($reel.AutoConfigURL) { $diff += "AutoConfigURL='$($reel.AutoConfigURL)'" }
    return $diff
}

# Envoie un message ntfy : d'abord en direct, sans proxy ; sinon par le proxy, qui laisse passer ntfy.sh
# sans identifiant. Renvoie $true si le message est parti.
function Send-Ntfy($Message, $Priorite) {
    if (-not (Test-Path $NtfyFile)) { Write-Log 'Alerte impossible : ntfy-topic.txt absent'; return $false }
    $topic = "$(Get-Content $NtfyFile -Raw)".Trim()
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $corps = [Text.Encoding]::UTF8.GetBytes($Message)
    foreach ($via in '', $ProxyDefaut, $ProxySecours) {
        try {
            $req = [Net.WebRequest]::Create("https://ntfy.sh/$topic")
            $req.Method      = 'POST'
            $req.Timeout     = 8000
            $req.ContentType = 'text/plain; charset=utf-8'
            $req.Proxy       = if ($via) { New-Object Net.WebProxy("http://$via") } else { $null }
            $req.Headers.Add('Title', "Proxy $env:COMPUTERNAME")
            $req.Headers.Add('Priority', $Priorite)
            $flux = $req.GetRequestStream(); $flux.Write($corps, 0, $corps.Length); $flux.Close()
            $req.GetResponse().Close()
            return $true
        } catch {
            $erreur = $_.Exception.Message
        }
    }
    Write-Log "Erreur ntfy : $erreur"
    return $false
}

# Note l'alerte, puis l'envoie ; si l'envoi échoue, elle est gardée et renvoyée plus tard
function Send-Alerte($Message) {
    Write-Log "ALERTE  $Message"
    $texte = "$(Get-Date -Format 'yyyy-MM-dd HH:mm')  $env:USERNAME : $Message"
    if (-not (Send-Ntfy $texte 'high')) { Add-Content $Attente $texte -Encoding UTF8 }
}

function Send-EnAttente {
    if (-not (Test-Path $Attente)) { return }
    $texte = (Get-Content $Attente -Encoding UTF8 | Select-Object -Last 20) -join "`n"
    if (-not $texte -or (Send-Ntfy "Alertes en retard :`n$texte" 'high')) { Remove-Item $Attente }
}

# Télécharge un fichier (octets) : en direct, sinon par le proxy sans identifiant. $null si échec.
function Get-Fichier($Url) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    foreach ($via in '', $ProxyDefaut, $ProxySecours) {
        try {
            $req = [Net.WebRequest]::Create($Url)
            $req.Timeout   = 8000
            $req.UserAgent = 'ProxySwitch'
            $req.Accept    = 'application/vnd.github.raw'
            $req.Proxy     = if ($via) { New-Object Net.WebProxy("http://$via") } else { $null }
            $rep = $req.GetResponse()
            $mem = New-Object IO.MemoryStream
            $rep.GetResponseStream().CopyTo($mem); $rep.Close()
            return , $mem.ToArray()
        } catch { $erreur = $_.Exception.Message }
    }
    Write-Log "Mise à jour impossible : $erreur"
    return $null
}

# Installe la version de GitHub si elle est différente et valide. Renvoie : 'maj', 'ajour' ou 'echec'.
function Update-Script {
    $neuf = Get-Fichier $MajUrl
    if (-not $neuf) { return 'echec' }
    if ([Convert]::ToBase64String($neuf) -eq [Convert]::ToBase64String([IO.File]::ReadAllBytes($PSCommandPath))) {
        Set-Content $MajFile (Get-Date -Format 's')
        return 'ajour'
    }
    # Refuser un fichier tronqué, une page d'erreur ou un script qui ne se lit pas
    $texte = [Text.Encoding]::UTF8.GetString($neuf).TrimStart([char]0xFEFF)
    $jetons = $null; $fautes = $null
    [Management.Automation.Language.Parser]::ParseInput($texte, [ref]$jetons, [ref]$fautes) | Out-Null
    if ($fautes.Count -gt 0 -or $texte -notmatch 'function Update-Script' -or $texte -notmatch '# FIN\s*$') {
        Write-Log 'Mise à jour refusée : fichier reçu invalide'
        return 'echec'
    }
    Copy-Item $PSCommandPath "$PSCommandPath.prev" -Force
    [IO.File]::WriteAllBytes("$PSCommandPath.new", $neuf)
    Move-Item "$PSCommandPath.new" $PSCommandPath -Force
    Set-Content $MajFile (Get-Date -Format 's')
    Write-Log 'Script mis à jour depuis GitHub'
    Send-Ntfy "Script mis à jour ($env:USERNAME)." 'low' | Out-Null
    return 'maj'
}

# Une vérification par heure au plus
function Update-SiBesoin {
    if ((Test-Path $MajFile) -and (Get-Item $MajFile).LastWriteTime -gt (Get-Date).AddHours(-1)) { return }
    Update-Script | Out-Null
}

if ($Update) {
    switch (Update-Script) {
        'maj'   { 'OK : nouvelle version installée (la surveillance redémarre dans les 5 minutes).' }
        'ajour' { 'OK : déjà à jour.' }
        default { 'ECHEC : voir switch-proxy.log.' }
    }
    return
}

if ($Test) {
    if (Send-Ntfy "Test : les alertes de $env:USERNAME fonctionnent." 'default') { 'OK : alerte de test envoyée.' }
    else { 'ECHEC : alerte non envoyée, voir switch-proxy.log.' }
    return
}

# État du proxy voulu sur le réseau actuel
function Get-Attendu {
    # Dernière connexion Wi-Fi réussie (événement 8001 du journal WLAN-AutoConfig)
    $profil = $null
    $ssid   = $null
    $evt = Get-WinEvent -LogName 'Microsoft-Windows-WLAN-AutoConfig/Operational' `
           -FilterXPath '*[System[EventID=8001]]' -MaxEvents 1 -ErrorAction SilentlyContinue
    if ($evt) {
        $data = @{}
        ([xml]$evt.ToXml()).Event.EventData.Data | ForEach-Object { $data[$_.Name] = $_.'#text' }
        # Ne retenir l'événement que si la carte Wi-Fi concernée est toujours connectée
        $carte = Get-NetAdapter | Where-Object { $_.InterfaceGuid -eq $data.InterfaceGuid -and $_.Status -eq 'Up' }
        if ($carte) {
            $profil = $data.ProfileName
            $ssid   = $data.SSID
        }
    }

    # Pas de Wi-Fi connecté (Ethernet…) : nom du réseau vu par Windows
    if (-not $profil) {
        $profil = (Get-NetConnectionProfile | Select-Object -ExpandProperty Name) -join ', '
    }

    # Accès direct sur WCDM, proxy partout ailleurs
    if ($profil -like '*WCDM*') {
        $serveur = $null
        $action  = 'proxy DÉSACTIVÉ'
    }
    else {
        $serveur = $ProxyDefaut
        $action  = "proxy FORCÉ : $ProxyDefaut"
    }

    $attendu = if ($serveur) {
        @{ ProxyEnable = 1; ProxyServer = $serveur; ProxyOverride = $ProxyBypass; AutoConfigURL = '' }
    } else {
        $actuel = Get-ItemProperty $RegPath
        @{ ProxyEnable = 0; ProxyServer = $actuel.ProxyServer; ProxyOverride = $actuel.ProxyOverride; AutoConfigURL = '' }
    }
    return @{ Etat = $attendu; Profil = $profil; Ssid = $ssid; Action = $action }
}

function Set-ProxySelonReseau {
    $r = Get-Attendu
    $r.Etat | ConvertTo-Json | Set-Content $Etat   # référence pour le mode -Check
    Set-ProxyState $r.Etat
    Write-Log "SSID='$($r.Ssid)'  Profil='$($r.Profil)'  ->  $($r.Action)"
}

# Le fichier de référence existe-t-il, et correspond-il au réseau actuel ?
function Test-Reference {
    if (-not (Test-Path $Etat)) { return $false }
    try { $ref = Get-Content $Etat -Raw | ConvertFrom-Json } catch { return $false }
    $r = Get-Attendu
    if (-not $r.Profil) { return $true }   # hors ligne : rien à comparer
    if ([int]$ref.ProxyEnable -ne $r.Etat.ProxyEnable) { return $false }
    return ($r.Etat.ProxyEnable -eq 0 -or
            ($ref.ProxyServer -eq $r.Etat.ProxyServer -and $ref.ProxyOverride -eq $r.Etat.ProxyOverride))
}

# Vérifie l'autre tâche planifiée : la réactive si elle a été désactivée, alerte si elle a disparu.
# Renvoie le problème trouvé, ou rien.
function Repair-Tache($Nom) {
    $t = Get-ScheduledTask -TaskName $Nom -ErrorAction SilentlyContinue
    if (-not $t) { return "tâche $Nom SUPPRIMÉE (à réinstaller)" }
    if ("$($t.State)" -eq 'Disabled') {
        Enable-ScheduledTask -TaskName $Nom -ErrorAction SilentlyContinue | Out-Null
        Start-ScheduledTask  -TaskName $Nom -ErrorAction SilentlyContinue
        return "tâche $Nom désactivée, réactivation demandée"
    }
}

# Sans fenêtre : les tâches lancent powershell.exe derrière conhost.exe --headless. Quand Windows Terminal est le
# terminal par défaut (Windows 11), -WindowStyle Hidden ne suffit pas : la fenêtre de la surveillance reste ouverte,
# et la fermer arrête la surveillance. Les tâches installées avant cette version sont converties ici, une seule fois,
# après un essai réussi de conhost --headless sur ce PC (sinon elles restent telles quelles).
$Conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$script:ConhostOk = $null
$script:Converties = @{}

function Test-Conhost {
    if ($null -ne $script:ConhostOk) { return $script:ConhostOk }
    $script:ConhostOk = $false
    $essai  = Join-Path $PSScriptRoot 'essai-conhost.ps1'
    $temoin = Join-Path $PSScriptRoot 'essai-conhost.ok'
    try {
        Remove-Item $temoin -ErrorAction SilentlyContinue
        Set-Content $essai "Set-Content (Join-Path `$PSScriptRoot 'essai-conhost.ok') 'ok'"
        # Même forme de ligne de commande que les tâches : -File et chemin entre guillemets
        $p = Start-Process $Conhost -PassThru -WindowStyle Hidden `
             -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$essai`""
        if ($p.WaitForExit(30000) -and (Test-Path $temoin)) { $script:ConhostOk = $true }
        else { Write-Log 'conhost --headless ne fonctionne pas sur ce PC : tâches laissées telles quelles' }
    } catch {
        Write-Log "conhost --headless indisponible : $($_.Exception.Message)"
    }
    Remove-Item $essai, $temoin -ErrorAction SilentlyContinue
    return $script:ConhostOk
}

# Fait lancer la tâche par conhost --headless si elle lance encore powershell.exe directement.
# Renvoie $true si la tâche vient d'être modifiée.
function Set-SansFenetre($Nom) {
    $t = Get-ScheduledTask -TaskName $Nom -ErrorAction SilentlyContinue
    if (-not $t -or @($t.Actions).Count -ne 1) { return $false }
    $a = @($t.Actions)[0]
    if ("$($a.Execute)" -notmatch '(^|\\)powershell(\.exe)?"?$') { return $false }
    if ($script:Converties[$Nom]) { return $false }   # un essai par exécution, pour ne pas remplir le journal
    $script:Converties[$Nom] = $true
    if (-not (Test-Conhost)) { return $false }
    try {
        $neuve = New-ScheduledTaskAction -Execute $Conhost -Argument "--headless powershell.exe $($a.Arguments)"
        Set-ScheduledTask -TaskName $Nom -Action $neuve -ErrorAction Stop | Out-Null
        Write-Log "Tâche $Nom : lancée sans fenêtre désormais (conhost --headless)"
        return $true
    } catch {
        Write-Log "Tâche $Nom : passage sans fenêtre impossible ($($_.Exception.Message))"
        return $false
    }
}

# Démarre la surveillance si elle ne tourne pas : par sa tâche, sinon directement.
# Sans risque de doublon : une seconde surveillance s'arrête d'elle-même (verrou dans le mode -Check).
function Start-Surveillance {
    if ("$((Get-ScheduledTask -TaskName 'ProxyWatchdog' -ErrorAction SilentlyContinue).State)" -eq 'Running') { return }
    Start-ScheduledTask -TaskName 'ProxyWatchdog' -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 5
    if ("$((Get-ScheduledTask -TaskName 'ProxyWatchdog' -ErrorAction SilentlyContinue).State)" -eq 'Running') { return }
    Write-Log 'Tâche ProxyWatchdog non démarrée, surveillance lancée directement'
    $arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Check"
    if (Test-Conhost) {
        Start-Process $Conhost -WindowStyle Hidden -ArgumentList "--headless powershell.exe $arguments"
    } else {
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList $arguments
    }
}

# Applis ou cartes réseau VPN actives (nom de l'appli, titre de fenêtre, carte virtuelle)
function Get-Vpn {
    $ignorer = '^(chrome|msedge|firefox|opera|brave|explorer|winword|excel|powerpnt|onenote|notepad|powershell.*|pwsh|code|WindowsTerminal)$'
    Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessName -notmatch $ignorer -and
                       ($_.ProcessName -match 'vpn|psiphon|wireguard|warp-svc' -or $_.MainWindowTitle -match 'vpn') } |
        ForEach-Object { if ($_.MainWindowTitle) { "$($_.ProcessName) ($($_.MainWindowTitle))" } else { $_.ProcessName } }
    Get-NetAdapter -ErrorAction SilentlyContinue |
        Where-Object { "$($_.Status)" -eq 'Up' -and "$($_.Name) $($_.InterfaceDescription)" -match 'vpn|tap-|wintun|wireguard' } |
        ForEach-Object { "carte réseau $($_.InterfaceDescription)" }
}

# --- Mode surveillance -------------------------------------------------------
if ($Check) {
    # Une seule surveillance à la fois
    try {
        $verrou = New-Object Threading.Mutex($false, 'Local\ProxyWatchdog')
        if (-not $verrou.WaitOne(0)) { return }
    } catch {
        # verrou abandonné (surveillance tuée) : on le reprend ; sinon il appartient à une surveillance
        # lancée en administrateur : elle tourne déjà
        if ("$($_.Exception.GetBaseException().GetType().Name)" -ne 'AbandonedMutexException') { return }
    }
    Write-Log 'Surveillance démarrée'

    # Tâches d'une ancienne installation : les passer sans fenêtre. Si la surveillance elle-même tourne encore
    # dans une fenêtre, elle s'arrête : sa tâche la relance sans fenêtre dans les 5 minutes.
    Set-SansFenetre 'ProxySwitch' | Out-Null
    if (Set-SansFenetre 'ProxyWatchdog') {
        Write-Log 'Surveillance relancée sans fenêtre par sa tâche dans les 5 minutes'
        return
    }

    $version = (Get-Item $PSCommandPath).LastWriteTimeUtc
    $vus     = @{}      # problèmes déjà signalés (une alerte par apparition)
    $tour    = 0
    while ($true) {
        try {
            # Script mis à jour : s'arrêter, la tâche relance la nouvelle version dans les 5 minutes
            if ((Get-Item $PSCommandPath).LastWriteTimeUtc -ne $version) { return }

            # 1) Toutes les 10 s : le proxy est-il celui attendu ? (2 s d'attente : changement de réseau en cours)
            if ((Test-Path $Etat) -and (Compare-ProxyState)) {
                Start-Sleep -Seconds 2
                $diff = Compare-ProxyState
                if ($diff) {
                    Set-ProxyState (Get-Content $Etat -Raw | ConvertFrom-Json)
                    Send-Alerte "$($diff -join ' | '). Proxy rétabli."
                }
            }

            # 2) Toutes les 30 s : VPN
            if ($tour % 3 -eq 0) {
                $vpn = @(Get-Vpn | Select-Object -Unique)
                $nouveaux = @($vpn | Where-Object { -not $vus["vpn:$_"] })
                foreach ($c in @($vus.Keys)) { if ($c -like 'vpn:*' -and $vpn -notcontains $c.Substring(4)) { $vus.Remove($c) } }
                foreach ($v in $nouveaux) { $vus["vpn:$v"] = $true }
                if ($nouveaux) { Send-Alerte "VPN détecté : $($nouveaux -join ', ')" }
            }

            # 3) Toutes les minutes : fichier de référence, autre tâche, alertes en retard, message du jour
            if ($tour % 6 -eq 0) {
                if (-not (Test-Reference)) {
                    Start-Sleep -Seconds 20   # la tâche ProxySwitch est peut-être en train de l'écrire
                    if (-not (Test-Reference)) {
                        Set-ProxySelonReseau
                        Send-Alerte 'expected.json supprimé, modifié ou pas à jour. Proxy rétabli selon le réseau.'
                    }
                }
                $pb = Repair-Tache 'ProxySwitch'
                if ($pb -and $vus['tache'] -ne $pb) { Send-Alerte $pb }
                $vus['tache'] = $pb
                Set-SansFenetre 'ProxySwitch' | Out-Null   # tâche réinstallée avec l'ancienne commande
                Send-EnAttente
                $jour = Get-Date -Format 'yyyy-MM-dd'
                if (-not (Test-Path $JourFile) -or "$(Get-Content $JourFile -Raw)".Trim() -ne $jour) {
                    if (Send-Ntfy "Surveillance active ($env:USERNAME)." 'low') { Set-Content $JourFile $jour }
                }
            }

            # 4) Toutes les 10 minutes : nouvelle version ? (téléchargement une fois par heure)
            if ($tour % 60 -eq 0) { Update-SiBesoin }
        } catch {
            Write-Log "Erreur surveillance : $($_.Exception.Message)"
        }
        $tour++
        Start-Sleep -Seconds 10
    }
}

# --- Mode changement de réseau -----------------------------------------------
Start-Sleep -Seconds 3   # laisse la connexion se stabiliser

Set-ProxySelonReseau

# La surveillance tourne-t-elle encore ?
$pb = Repair-Tache 'ProxyWatchdog'
if ($pb) { Send-Alerte $pb }
Send-EnAttente
Update-SiBesoin
Start-Surveillance   # à l'ouverture de session et à chaque connexion réseau
# FIN
