# Setup des PC Windows : ProxySwitch

> Retour au [README](../README.md).

Bascule automatiquement le proxy Windows selon le réseau Wi‑Fi auquel le poste se connecte.

| Réseau | Proxy appliqué |
|---|---|
| Profil contenant `WCDM` | Désactivé |
| Tout autre réseau | `http://kids-proxy.flox-arts.net:8443` |

`kids-proxy.flox-arts.net` est un CNAME (zone `flox-arts.net`, chez OVH) vers le serveur en service. Pour passer à
l'autre serveur, changer ce CNAME : rien à faire sur les PC. Les deux serveurs ont les mêmes comptes et mots de passe.
Si ce nom ne répond pas, les alertes et la mise à jour du script passent par `nk-h2k4g2.flox-arts.net:8443`.

## Mise à jour automatique

Une fois installé, le script se met à jour tout seul : la tâche `ProxyWatchdog` compare **toutes les heures** le
fichier du PC à celui de la branche `main` et le remplace s'il est différent (donc aussi si quelqu'un l'a modifié).
La nouvelle version démarre dans les 5 minutes et une notification discrète « Script mis à jour » arrive.
Un fichier incomplet ou illisible est refusé ; l'ancienne version reste dans `Switch-Proxy.ps1.prev`.

**Il suffit donc de fusionner une MR.** Pour forcer tout de suite :

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ProxySwitch\Switch-Proxy.ps1" -Update
```

Ne sont pas mis à jour automatiquement : les tâches planifiées (sauf leur passage sans fenêtre), `ntfy-topic.txt` et
`Kids-Firewall.ps1`.

## Mettre à jour à la main (version sans mise à jour automatique)

**Dans la session Windows de l'enfant**, PowerShell normal (pas besoin d'être administrateur) :

```powershell
$d = "$env:LOCALAPPDATA\ProxySwitch"
Invoke-WebRequest -UseBasicParsing -Headers @{ Accept = 'application/vnd.github.raw' } -OutFile "$d\Switch-Proxy.ps1" `
    -Uri 'https://api.github.com/repos/fmonthel/blocked-domain/contents/Switch-Proxy.ps1?ref=main'
Stop-ScheduledTask  -TaskName ProxyWatchdog
Start-ScheduledTask -TaskName ProxySwitch
Start-ScheduledTask -TaskName ProxyWatchdog
powershell -ExecutionPolicy Bypass -File "$d\Switch-Proxy.ps1" -Test
```

La dernière ligne doit afficher `OK` et une notification doit arriver sur le téléphone. Puis faire le
[test complet](#4-tester-les-alertes). Si une tâche n'existe pas, suivre l'installation ci-dessous.

> [!NOTE]
> Téléchargement par `api.github.com`, que le proxy laisse passer sans identifiant (pas `raw.githubusercontent.com`).

Première installation : étapes 1 à 4, aussi dans la session de l'enfant.

## Prérequis

- Windows 10 / 11
- PowerShell 5.1 ou supérieur
- Aucun droit administrateur requis (le proxy est un réglage utilisateur, `HKCU`)

> [!NOTE]
> Le script n'utilise pas `netsh wlan` : il lit le profil et le SSID dans le journal
> `Microsoft-Windows-WLAN-AutoConfig/Operational` (événement `8001`). Il fonctionne donc
> **même avec la localisation désactivée**.

## 1. Installer le script

Télécharger le script depuis ce dépôt dans `%LOCALAPPDATA%\ProxySwitch\` :

```powershell
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\ProxySwitch" | Out-Null
Invoke-WebRequest -UseBasicParsing -Headers @{ Accept = 'application/vnd.github.raw' } `
    -Uri 'https://api.github.com/repos/fmonthel/blocked-domain/contents/Switch-Proxy.ps1?ref=main' `
    -OutFile "$env:LOCALAPPDATA\ProxySwitch\Switch-Proxy.ps1"

# Topic ntfy pour les alertes (gardé en local, jamais dans le dépôt)
# Remplacer <ton-topic> par le vrai nom avant de coller !
Set-Content "$env:LOCALAPPDATA\ProxySwitch\ntfy-topic.txt" '<ton-topic>'
```

Pour modifier les proxys ou les règles, éditer les variables en haut de
`%LOCALAPPDATA%\ProxySwitch\Switch-Proxy.ps1`.

> [!TIP]
> Dans les réglages Windows, le proxy s'écrit `hôte:port` sans `http://` : c'est un proxy HTTP par défaut.

## 2. Créer la tâche planifiée

À exécuter une seule fois dans PowerShell. La tâche se déclenche :

- à **chaque connexion réseau** (événement `10000` du journal `Microsoft-Windows-NetworkProfile/Operational`) ;
- à **l'ouverture de session**.

```powershell
$Script = "$env:LOCALAPPDATA\ProxySwitch\Switch-Proxy.ps1"

# Déclencheur sur événement « réseau connecté »
$cls  = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
$trigEvent = New-CimInstance -CimClass $cls -ClientOnly
$trigEvent.Enabled = $true
$trigEvent.Subscription = '<QueryList><Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"><Select Path="Microsoft-Windows-NetworkProfile/Operational">*[System[EventID=10000]]</Select></Query></QueryList>'

$trigLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME

$action    = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
             -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`""
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName 'ProxySwitch' -Trigger $trigEvent, $trigLogon `
    -Action $action -Principal $principal -Settings $settings -Force
```

> [!NOTE]
> `conhost.exe --headless` lance PowerShell **sans aucune fenêtre**. Avec seulement `-WindowStyle Hidden`, Windows 11
> ouvre quand même une fenêtre Windows Terminal quand c'est le terminal par défaut, et celle de la surveillance reste
> ouverte. Les tâches créées avec l'ancienne commande (`powershell.exe`) sont converties automatiquement par le
> script (voir [Fenêtre PowerShell ouverte](#fenêtre-powershell-ouverte)).

> [!IMPORTANT]
> En cas d'erreur « Accès refusé », relancer ce bloc dans un PowerShell **administrateur**.
> La tâche s'exécutera quand même sous le compte utilisateur.

## 3. Surveillance et alertes

Une seconde tâche lance `Switch-Proxy.ps1 -Check`, qui surveille **en continu** ; si elle est arrêtée, elle est
relancée dans les 5 minutes. Une notification [ntfy](https://ntfy.sh) est envoyée quand :

| Événement | Délai | Action |
|---|---|---|
| Proxy désactivé ou modifié, exceptions, script PAC | 10 s | proxy rétabli |
| Appli, fenêtre ou carte réseau VPN active | 30 s | alerte seulement |
| `expected.json` supprimé ou modifié | 1 min | proxy rétabli |
| Tâche `ProxySwitch` désactivée ou supprimée | 1 min | réactivation si possible |
| Tâche `ProxyWatchdog` désactivée ou supprimée | au prochain changement de réseau ou ouverture de session | réactivation si possible |

- L'alerte part **en direct, sans proxy** ; sinon par le proxy, qui laisse passer `ntfy.sh` **sans identifiant**.
- Sans connexion, l'alerte est gardée et envoyée plus tard.
- Chaque jour d'utilisation, un message discret « Surveillance active » arrive. **S'il manque un jour où le PC a
  servi, la surveillance a été supprimée** : c'est le seul signe si les deux tâches ont été effacées.

```powershell
$Script    = "$env:LOCALAPPDATA\ProxySwitch\Switch-Proxy.ps1"
$trigger   = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5)
$logon     = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$action    = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
             -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`" -Check"
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -StartWhenAvailable

Register-ScheduledTask -TaskName 'ProxyWatchdog' -Trigger $trigger, $logon `
    -Action $action -Principal $principal -Settings $settings -Force
```

Pour recevoir les alertes : installer l'application **ntfy** (Android / iOS) et s'abonner au topic.

> [!WARNING]
> Sans droits administrateur, les tâches et les fichiers appartiennent à l'utilisateur surveillé :
> il peut les supprimer. Le topic ntfy est public : quiconque connaît son nom peut le lire ou y publier.

La surveillance démarre à l'ouverture de session ; `ProxySwitch` la relance aussi à chaque connexion réseau.
En cas de doute :

```powershell
Get-ScheduledTask ProxyWatchdog | Select-Object TaskName, State      # Running attendu
Get-ScheduledTaskInfo ProxyWatchdog                                  # LastRunTime, LastTaskResult
Get-Content "$env:LOCALAPPDATA\ProxySwitch\switch-proxy.log" -Tail 10
```

Dans le Planificateur de tâches, `ProxyWatchdog` affiche souvent **0x800710E0** comme dernier résultat : c'est
normal. Toutes les 5 minutes, la tâche essaie de se relancer ; Windows refuse car la surveillance tourne déjà
(« une seule instance »), et note ce refus.

### Fenêtre PowerShell ouverte

Une fenêtre (Windows Terminal, titre `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`) qui reste
ouverte est la surveillance lancée par une tâche d'une ancienne installation. La fermer arrête la surveillance
jusqu'au déclenchement suivant (5 minutes au plus), puis la fenêtre revient.

Le script corrige les tâches tout seul : après sa mise à jour, la surveillance passe les deux tâches en
`conhost.exe --headless` (après un essai réussi sur ce PC), s'arrête, et sa tâche la relance sans fenêtre dans les
5 minutes. Le journal note « lancée sans fenêtre désormais ». Pour le faire tout de suite, dans la session de
l'enfant :

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ProxySwitch\Switch-Proxy.ps1" -Update
Stop-ScheduledTask  -TaskName ProxyWatchdog
Start-ScheduledTask -TaskName ProxyWatchdog   # convertit les tâches et s'arrête
Start-Sleep -Seconds 15
Start-ScheduledTask -TaskName ProxyWatchdog   # surveillance sans fenêtre
```

## 4. Tester les alertes

1. Sur le téléphone : application **ntfy**, abonnée au topic de `ntfy-topic.txt`.
2. Sur le PC : Paramètres > Réseau et Internet > Proxy, désactiver le proxy (sur un autre réseau que `WCDM`).
3. En 15 secondes environ, le proxy doit se réactiver et l'alerte arriver.

## 5. Pare-feu : empêcher de contourner le proxy (VPN) - administrateur requis

Une appli VPN peut ignorer le proxy Windows et se connecter directement. `Kids-Firewall.ps1` bloque, pour
les comptes des enfants seulement, toute connexion sortante sauf vers les ports du proxy (3128 et 8443).
Sur le réseau `WCDM`, le blocage est levé automatiquement (accès direct) ; il revient sur tout autre réseau.

Depuis le compte **administrateur** du parent, dans un PowerShell administrateur :

```powershell
Get-LocalUser    # noms des comptes
$f = "$env:TEMP\Kids-Firewall.ps1"
Invoke-WebRequest -UseBasicParsing -Headers @{ Accept = 'application/vnd.github.raw' } -OutFile $f `
    -Uri 'https://api.github.com/repos/fmonthel/blocked-domain/contents/Kids-Firewall.ps1?ref=main'
powershell -ExecutionPolicy Bypass -Command "& '$f' -Install -Account '<compte>'"
```

Journal : `C:\Program Files\KidsFirewall\kids-firewall.log`. Pour tout retirer : même commande avec `-Uninstall`.

> [!WARNING]
> Les comptes des enfants doivent être **standard** (pas administrateur). Hors `WCDM`, les portails de connexion Wi-Fi ne s'ouvrent pas.

## Utilisation

Forcer une exécution immédiate :

```powershell
Start-ScheduledTask -TaskName ProxySwitch
```

Consulter le journal :

```powershell
Get-Content "$env:LOCALAPPDATA\ProxySwitch\switch-proxy.log" -Tail 5
```

Exemple de sortie :

```
2026-10-08 09:12:41  SSID='Flox-arts.net'  Profil='Flox-arts.net'  ->  proxy FORCÉ : kids-proxy.flox-arts.net:8443
```

## Désinstallation

```powershell
Unregister-ScheduledTask -TaskName ProxySwitch -Confirm:$false
Unregister-ScheduledTask -TaskName ProxyWatchdog -Confirm:$false
Remove-Item "$env:LOCALAPPDATA\ProxySwitch" -Recurse
```

## Limites

- Seul le proxy **utilisateur** (WinINet : Edge, Chrome, la plupart des applications) est modifié.
  Les services utilisant **WinHTTP** nécessitent `netsh winhttp set proxy` (administrateur).
- L'utilisateur peut encore désactiver le proxy : il est rétabli en quelques secondes, avec une alerte.
  Pour un verrouillage strict, passer par une GPO (administrateur).
- Les tâches tournent sans fenêtre, mais l'enfant peut toujours arrêter `powershell.exe` dans le Gestionnaire des
  tâches : la surveillance revient dans les 5 minutes.
