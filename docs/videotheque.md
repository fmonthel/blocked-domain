# Vidéothèque (Video Library)

Copie locale de chaînes YouTube éducatives sur **aphrodite** (sur nicomaque jusqu'au 2026-12-29), servie par un site façon YouTube
(interface en anglais). Pas de connexion : les enfants y passent par le proxy (déjà authentifié) ; les
accès extérieurs directs sont limités et surveillés (voir « Protection contre les abus »).

## Ajouter / retirer une chaîne

Modifier [`videotheque/chaines.conf`](../videotheque/chaines.conf) par pull request (une URL de chaîne par ligne,
ex. `https://www.youtube.com/@YMONKA`). Après fusion :
- la synchro (15 min) installe la nouvelle liste sur aphrodite ;
- la nuit suivante (01:30), `vt-sync.py` commence à copier la chaîne, des vidéos les plus récentes aux plus
  anciennes, avec un budget par nuit (40 vidéos par défaut) : une grosse chaîne met donc plusieurs semaines ;
- ensuite, chaque nuit, seulement les nouvelles vidéos (et le dimanche une repasse complète).

Une chaîne retirée disparaît du site ; ses fichiers restent sur le serveur (suppression à la demande).
Seul l'onglet « Vidéos » est copié (pas de Shorts, pas de directs), en 720p maximum (H.264, pas de réencodage).

### Mode « à la demande » (grosses chaînes)

`https://www.youtube.com/@Chaine  mode=demand  keep=10  expire=30`

- Chaque nuit : catalogue complet (titres, durées) et miniatures **copiées sur aphrodite** (ytimg.com reste
  bloqué pour les enfants), plus les `keep` vidéos les plus récentes.
- Les autres vidéos portent l'étiquette « On demand » : au premier clic, le site affiche « Preparing your
  video… » avec l'avancement (~1 min pour une vidéo de 8 min), puis la lance. Les clics suivants sont instantanés.
- Une vidéo non regardée depuis `expire` jours est effacée (sauf les `keep` plus récentes) ; elle reste au
  catalogue et sera recopiée au prochain clic.
- Service `videotheque-demande` (`vt-demande.py`, 127.0.0.1:8091, nginx `/api/`) : n'accepte que les vidéos
  du catalogue d'une chaîne « demand » (impossible de faire télécharger une autre vidéo YouTube), une à la
  fois, file de 5, 60 par jour au plus.
- YouTube reste entièrement bloqué par le proxy : c'est aphrodite qui télécharge, les enfants ne voient
  que la vidéothèque.

## Fichiers du dépôt → serveur

| Dépôt | Installé dans |
|---|---|
| `videotheque/chaines.conf` | `/opt/videotheque/chaines.conf` |
| `videotheque/vt-sync.py` | `/opt/videotheque/vt-sync.py` |
| `videotheque/vt-demande.py` | `/opt/videotheque/vt-demande.py` |
| `videotheque/videotheque-demande.service` | `/etc/systemd/system/videotheque-demande.service` |
| `videotheque/vt-trusted.sh` | `/opt/videotheque/vt-trusted.sh` |
| `videotheque/videotheque.cron` | `/etc/cron.d/videotheque` |
| `videotheque/nginx-videotheque.conf` | `/etc/nginx/sites-available/videotheque` |
| `videotheque/fail2ban-videotheque.conf` | `/etc/fail2ban/jail.d/videotheque.conf` |
| `videotheque/fail2ban-filter-videotheque-scan.conf` | `/etc/fail2ban/filter.d/videotheque-scan.conf` |
| `videotheque/web/*` | `/opt/videotheque/web/` |

`sync-from-github.sh` n'installe ces fichiers que si `/etc/videotheque/enabled` existe (préparation unique du
serveur, faite hors dépôt : volume `/srv/videotheque` (RAID 5 de disques USB), nginx, ffmpeg, yt-dlp dans `/opt/videotheque/venv`,
QuickJS-NG `/usr/local/bin/qjs`, utilisateur `videotheque`, certbot et certificat Let's Encrypt, petit site nginx « acme » sur le port 80,
pare-feu 80/443). nicomaque les ignore. Le site du dépôt exige le certificat : il doit exister avant le
premier déploiement (sinon `nginx -t` échoue et la synchro garde l'ancienne version).

## Accès

- Site : `https://videos.flox-arts.net/` — ports 443 et 80 redirigés par le routeur vers aphrodite.
  nginx y sert aussi le site de dev d'Ombrovo (hors dépôt) : la vidéothèque ne répond qu'à son propre nom. Pas de connexion.
  Certificat Let's Encrypt renouvelé automatiquement (`certbot.timer`, méthode webroot `/var/www/letsencrypt`,
  nginx rechargé après chaque renouvellement). Le port 80 ne sert qu'aux vérifications de Let's Encrypt et
  redirige tout le reste vers https. L'ancien port 8090 n'existe plus.
- La même adresse marche partout : à la maison (par Internet, le site est dans l'autre maison ; les appareils
  arrivent avec l'IP publique de la maison), à l'extérieur, via les proxys et via le VPN.
- Via le proxy d'aphrodite : `/etc/hosts` d'aphrodite fait pointer le nom vers 127.0.0.1 (trafic local).
- Via le VPN d'aphrodite : BIND (zone RPZ locale `/etc/bind/db.rpz.local`, propre au serveur) répond
  `192.168.18.210` pour ce nom. Via le proxy ou le VPN de nicomaque : adresse publique d'aphrodite.
- Via les proxys (Squid) : `CONNECT videos.flox-arts.net:443`, autorisé comme tout site https.

## Protection contre les abus

Sources **de confiance**, jamais limitées ni bannies : proxy d'aphrodite (127.0.0.1), son réseau local
(192.168.18.0/24), VPN (10.10.10.0/24), IP publique de la maison (proxy de nicomaque, appareils de la maison)
et IP publique d'aphrodite (appareils de son réseau via le NAT loopback) ; ces deux IP dynamiques sont résolues toutes les
5 min par `vt-trusted.sh`. On se fie à l'IP source, pas aux en-têtes `Via` / `X-Forwarded-For` (falsifiables).
nginx note dans le journal `1` (confiance) ou `0` (extérieur) en 2e champ.

Pour l'**extérieur** :

| Protection | Règle |
|---|---|
| nginx : pages, catalogue, miniatures | 10 requêtes/s par IP (rafale 60), sinon 429 |
| nginx : vidéos | 4 connexions simultanées, 1 Mo/s par connexion (720p ≈ 0,15 Mo/s) |
| fail2ban `videotheque-limit` | bannie 1 h (croissant) après 20 refus 429 en 1 min |
| fail2ban `videotheque-scan` | bannie après 15 erreurs (400/403/404/405) en 10 min (robots `/wp-login`, `/.env`…) |
| server-watch | alerte par courriel si le trafic extérieur dépasse 3 Go en 1 h, si le site ou la synchro de nuit ne vont pas, ou si le certificat expire dans moins de 14 jours |

```bash
fail2ban-client status videotheque-limit ; fail2ban-client status videotheque-scan
fail2ban-client set videotheque-scan unbanip <IP>     # débannir
certbot certificates                                  # expiration du certificat
awk '$2==0' /var/log/nginx/videotheque.access.log | tail   # requêtes extérieures
```

## Sur le serveur

```bash
tail -f /var/log/videotheque/vt-sync.log              # dernière synchro
cat /srv/videotheque/status.json                      # bilan (lu par la supervision)
sudo -u videotheque python3 -B /opt/videotheque/vt-sync.py --max 5    # synchro manuelle limitée
sudo -u videotheque python3 -B /opt/videotheque/vt-sync.py --index-only  # reconstruire library.json
curl -s http://127.0.0.1:8091/api/health                # service à la demande (file, nb du jour)
journalctl -u videotheque-demande -n 20                 # téléchargements à la demande
```

Réglages propres au serveur (facultatif) : `/etc/videotheque/local.conf`, section `[vt]` :
`max_par_nuit`, `duree_max_heures`, `hauteur_max`.

## Quand YouTube casse yt-dlp

yt-dlp est mis à jour chaque lundi (`pip install -U "yt-dlp[default]"`). Si `status.json` signale une erreur
(défi JavaScript, format indisponible, refus répétés), la supervision envoie une alerte ; mettre à jour yt-dlp à la
main et relancer une synchro limitée. yt-dlp utilise QuickJS-NG comme moteur JavaScript (choisi pour nicomaque,
en i686 : pas de deno ni de node ≥ 22).

### Refus de YouTube (« Sign in to confirm you're not a bot », 429)

Souvent passagers : la même vidéo peut être refusée puis acceptée quelques minutes plus tard. `vt-sync.py` :
- retente les vidéos refusées en fin de nuit (2 essais, après 10 à 15 min de pause, 10 vidéos au plus en plus
  du budget), puis les nuits suivantes (liste `refused` de `state.json`) ;
- arrête tout pour la nuit après 3 vidéos refusées de suite ;
- ne marque jamais une chaîne « complète » après un refus : le rattrapage continue la nuit suivante ;
- ne signale une erreur que si la même vidéo est refusée 3 nuits, ou si la nuit est arrêtée sans aucune copie.

Si l'alerte persiste : baisser `max_par_nuit` et attendre quelques jours. Pas de cookies d'un compte Google :
ils expirent, et le compte pourrait être suspendu.

Usage strictement familial et privé : les vidéos ne sont pas redistribuées ; l'adresse n'est pas publiée.
