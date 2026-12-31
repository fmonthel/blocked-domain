# Proxy familial

Contrôle parental maison : les appareils des enfants passent par un proxy **Squid** avec identifiant,
qui bloque une liste de domaines (adulte, vidéo, réseaux sociaux, jeux, IA, jeux d'argent, VPN…)
et envoie chaque soir un rapport par e-mail aux parents.

Deux serveurs indépendants, configurés à l'identique :

| Serveur | Rôle | Réseau | Accès depuis Internet |
|---|---|---|---|
| **nicomaque** (Debian 12, Squid 5.7) | proxy et VPN | `192.168.18.245` | `nk-h2k4g2.flox-arts.net:8443` (routeur : 8443 → 3128) |
| **aphrodite** (mini PC, Debian 13, Squid 6.13) | proxy et VPN, autre site ; héberge la [vidéothèque](docs/videotheque.md) | `192.168.18.210` | `nk-j8b3b7.flox-arts.net:8443` |

Les PC des enfants utilisent `kids-proxy.flox-arts.net:8443`, un CNAME (chez OVH) vers le serveur en service :
pour passer de l'un à l'autre, changer ce CNAME.

## Schéma

```mermaid
flowchart LR
    subgraph Enfants["Appareils des enfants"]
        PC["PC Windows<br/>ProxySwitch"]
        TEL["iPhone<br/>WireGuard"]
    end

    subgraph Maison["Maison - 192.168.18.0/24"]
        R1["Routeur<br/>NAT 8443 → 3128"]
        subgraph N["nicomaque"]
            SQ1["Squid :3128 / :8443<br/>auth + blocklist"]
            WG1["WireGuard :51820<br/>+ BIND 10.10.10.1"]
            CR1["cron<br/>synchro (15 min)<br/>blocklist (horaire)<br/>rapport 21:00"]
        end
    end

    subgraph Site2["Autre site"]
        R2["Routeur<br/>8443, 51820"]
        subgraph A["aphrodite"]
            SQ2["Squid :3128 / :8443"]
            WG2["WireGuard + BIND"]
            CR2["cron"]
        end
    end

    GH[("GitHub (main)<br/>blocklist, configs, scripts")]
    WEB(("Internet"))
    MAIL["Gmail SMTP :587<br/>→ e-mail aux parents"]

    PC -- "kids-proxy…:8443" --> DNS{"CNAME<br/>kids-proxy"}
    DNS -. "nicomaque en service" .-> R1 --> SQ1
    DNS -. "aphrodite en service" .-> R2
    TEL -- "VPN" --> R1 --> WG1
    TEL -. "secours" .-> R2 --> WG2
    SQ1 --> WEB
    SQ2 --> WEB
    R2 --> SQ2
    GH -- "sync-from-github.sh<br/>update-squid-blocklist.sh" --> CR1 & CR2
    CR1 & CR2 -- "daily-squid-report.py" --> MAIL
```

## Ce qui est bloqué

- **`blocked_domains.txt`** : la liste, rechargée toutes les heures par chaque serveur.
  Une entrée `.exemple.com` bloque le domaine et tous ses sous-domaines.
  Toute modification passe par une MR ; une fois fusionnée, les serveurs l'appliquent dans l'heure.
  Une entrée sans point au début (`sites.google.com`) bloque seulement cet hôte : c'est le moyen de
  garder un grand domaine (Google, Microsoft…) tout en bloquant un de ses sous-domaines.
  Le rapport du soir détaille les sous-domaines visités sous chaque site autorisé : copier le nom voulu.
  Les pages d'un même hôte (`exemple.com/jeux`) ne se distinguent pas en HTTPS.
- **Liste publique VPN / proxys / Tor / DNS chiffré**
  ([HaGeZi](https://github.com/hagezi/dns-blocklists), environ 15 000 domaines) : chaque serveur la
  télécharge toutes les 8 heures et l'ajoute à notre liste. Pour débloquer un de ses domaines, ajouter
  la ligne `# allow: exemple.com` dans `blocked_domains.txt`.
- **Mot-clé** : tout domaine contenant `jeu`, `jeux` (mais pas `jeunesse`), `game` ou `vpn`.
- **Adresse IP au lieu d'un nom** (`https://1.2.3.4`) : bloquée. Les applis VPN (X-VPN…) se rabattent
  sur des adresses de serveurs intégrées quand leurs domaines sont bloqués. Les adresses privées
  (routeur, imprimante : `192.168.…`, `10.…`) restent permises. Le rapport du soir montre ces tentatives.
- **Microsoft sans identifiant** : Office, Windows Update et la connexion au compte Microsoft
  passent sans login (Office refuse l'authentification Basic du proxy). La liste de blocage
  s'applique quand même : Copilot et le Microsoft Store (installation et mise à jour des applis) restent bloqués.
- **Page de blocage** « Homework time! » (en anglais) pour les sites en `http://`.
  Pour les sites en `https://`, le navigateur affiche sa propre page d'erreur
  (un navigateur n'affiche jamais une page envoyée par un proxy pour un site HTTPS).

## Mise à jour automatique des serveurs

Les serveurs suivent la branche `main` : **il suffit de fusionner une MR**.

| Quoi | Par qui | Délai |
|---|---|---|
| `blocked_domains.txt` | `update-squid-blocklist.sh` | à l'heure pile |
| configs Squid / BIND, page de blocage, scripts, tâches cron | `sync-from-github.sh` | 15 min au plus |

`sync-from-github.sh` ne fait rien si le dernier commit de `main` est déjà déployé. Sinon il télécharge
le dépôt, **vérifie chaque fichier avant de l'installer** (`bash -n`, syntaxe Python, `squid -k parse`,
`named-checkconf`), recharge Squid ou BIND seulement si leurs fichiers ont changé, et remet l'ancienne
version si Squid ne redémarre pas. Un fichier invalide n'est pas installé et la synchro réessaie au
passage suivant.

Suivi sur un serveur :

```bash
tail /var/log/squid-sync.log                 # ce qui a été déployé
cat /root/squid/.deployed-commit             # commit en place
/root/squid/sync-from-github.sh --dry-run    # ce qui changerait, sans rien installer
/root/squid/sync-from-github.sh --force      # redéployer maintenant
```

## PC des enfants : alertes et mise à jour automatique

`Switch-Proxy.ps1` choisit le proxy selon le réseau, puis surveille le PC en continu :

- **alerte ntfy** sur le téléphone des parents si le proxy est désactivé ou modifié (il est rétabli en quelques
  secondes), si une tâche est désactivée ou si un VPN est détecté. Aucun identifiant proxy nécessaire ;
- **mise à jour automatique** : le script se compare toutes les heures à la branche `main` et se remplace s'il
  est différent. Là aussi, **il suffit de fusionner une MR** ;
- **message quotidien** « Surveillance active » : s'il manque un jour où le PC a servi, vérifier le PC.

Installation, test et dépannage : [Setup des PC Windows](docs/windows-setup.md).

## Contenu du dépôt

| Chemin | Description | Installé sur les serveurs dans |
|---|---|---|
| [`blocked_domains.txt`](blocked_domains.txt) | liste des domaines bloqués | `/etc/squid/blocked_domains.txt` (par le script) |
| [`squid/squid.conf`](squid/squid.conf) | configuration Squid (identique sur les 2 serveurs) | `/etc/squid/squid.conf` |
| [`squid/errors/ERR_HOMEWORK`](squid/errors/ERR_HOMEWORK) | page de blocage | `/etc/squid/errors-custom/` |
| [`scripts/update-squid-blocklist.sh`](scripts/update-squid-blocklist.sh) | télécharge la liste, recharge Squid, revient en arrière en cas d'erreur | `/root/squid/` |
| [`scripts/daily-squid-report.py`](scripts/daily-squid-report.py) | rapport quotidien HTML par enfant (navigateurs / applications, autorisés / bloqués) | `/root/squid/` |
| [`scripts/report.conf.example`](scripts/report.conf.example) | configuration du rapport (destinataires, SMTP) | `/root/squid/report.conf` |
| [`scripts/sync-from-github.sh`](scripts/sync-from-github.sh) | déploie la dernière version de `main` (configs, scripts, cron) | `/root/squid/` |
| [`scripts/squid-proxy.cron`](scripts/squid-proxy.cron) | tâches planifiées (synchro, blocklist, rapport) | `/etc/cron.d/squid-proxy` |
| [`bind/named.conf.options`](bind/named.conf.options) | DNS des clients VPN (requêtes amont en TCP) | `/etc/bind/` |
| [`wireguard/wg0.conf.example`](wireguard/wg0.conf.example) | VPN (sans les clés) | `/etc/wireguard/wg0.conf` |
| [`system/`](system/) | IPv6 désactivé, `resolv.conf` | `/etc/sysctl.d/`, `/etc/` |
| [`Kids-Firewall.ps1`](Kids-Firewall.ps1) | pare-feu des PC : bloque le contournement du proxy, sauf sur WCDM | `C:\Program Files\KidsFirewall\` |
| [`Switch-Proxy.ps1`](Switch-Proxy.ps1), [`get-ssid.ps1`](get-ssid.ps1) | bascule automatique du proxy sur les PC Windows, alertes, mise à jour automatique | `%LOCALAPPDATA%\ProxySwitch\` |

## Documentation

- [Installation d'un serveur](docs/server-setup.md)
- [Setup des PC Windows (ProxySwitch)](docs/windows-setup.md)

> [!CAUTION]
> Ce dépôt est **public**. N'y mettez jamais de mot de passe, de clé WireGuard,
> de fichier `/etc/squid/passwords` ni le mot de passe d'application SMTP.
