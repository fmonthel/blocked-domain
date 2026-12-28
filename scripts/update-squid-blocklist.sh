#!/bin/bash
# Update Squid blocklist (GitHub list + public VPN/proxy bypass list), reload Squid, roll back on failure.
# Install: /root/squid/update-squid-blocklist.sh (chmod 755, owner root), run hourly from root's crontab
set -u

# GitHub contents API with raw output: always serves the latest commit
# (raw.githubusercontent.com is cached up to 5 min after a push)
URL="https://api.github.com/repos/fmonthel/blocked-domain/contents/blocked_domains.txt?ref=main"
DEST="/etc/squid/blocked_domains.txt"
BACKUP="${DEST}.bak"
LOCK="/run/update-squid-blocklist.lock"
TAG="squid-blocklist"
TMP="$(mktemp)"

# Public list of VPN / web proxy / Tor / encrypted DNS domains (HaGeZi, updated daily), added to
# our own list. To let one of its domains through, add to blocked_domains.txt: "# allow: example.com"
VPN_URL="https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/doh-vpn-proxy-bypass-onlydomains.txt"
VPN_LIST="/etc/squid/vpn_domains.txt"      # last good copy, used when the download fails
VPN_MIN=5000                               # fewer entries than this = broken download, ignored
# never blocked as a whole by the public list, even if it lists them by mistake
VPN_NEVER="flox-arts.net github.com githubusercontent.com ntfy.sh google.com googleapis.com gstatic.com microsoft.com office.com office.net live.com microsoftonline.com sharepoint.com windowsupdate.com apple.com icloud.com cloudflare.com cloudflare.net cloudfront.net amazonaws.com akamaized.net fastly.net azureedge.net windows.net"
VPN_TMP="$(mktemp)"; MERGED="$(mktemp)"

log() { logger -t "$TAG" "$*"; echo "$(date '+%F %T') $*"; }
trap 'rm -f "$TMP" "$VPN_TMP" "$MERGED"' EXIT

# Prevent overlapping runs
exec 9>"$LOCK"
flock -n 9 || { log "Another run in progress, exiting"; exit 0; }

# 1) Download new list
if ! curl -fsSL --max-time 60 --retry 2 -H "Accept: application/vnd.github.raw" -o "$TMP" "$URL"; then
    log "Download failed, keeping current file"
    exit 1
fi
if [ ! -s "$TMP" ]; then
    log "Downloaded file is empty, keeping current file"
    exit 1
fi

# 1b) Refresh the public VPN list (at most every 8 hours); a failure never blocks our own list
if [ -z "$(find "$VPN_LIST" -mmin -480 2>/dev/null)" ]; then
    if curl -fsSL --max-time 60 --retry 2 "$VPN_URL" \
         | tr -d '\r' | grep -E '^[a-z0-9_-]+(\.[a-z0-9_-]+)+$' > "$VPN_TMP" \
       && [ "$(wc -l < "$VPN_TMP")" -ge "$VPN_MIN" ]; then
        install -m 644 -o root -g root "$VPN_TMP" "$VPN_LIST"
    else
        log "VPN list download failed or too short, keeping the previous copy"
    fi
fi

# 1c) Merge: our list as is, then the public list; entries already covered by a parent are
# dropped (Squid warns about overlaps)
if [ -s "$VPN_LIST" ]; then
    if awk -v never="$VPN_NEVER" '
        function covered(h,   p) {            # a parent domain is blocked with its subdomains
            p = h
            while (index(p, ".")) {
                p = substr(p, index(p, ".") + 1)
                if (p in wide) return 1
            }
            return 0
        }
        BEGIN { n = split(never, a, " "); for (i = 1; i <= n; i++) skip[a[i]] = 1 }
        FNR == 1 { file++ }
        file == 1 && /^# allow: / { skip[$3] = 1 }
        file == 1 { if (/^\./) { wide[substr($1, 2)] = 1 }; line[++m] = $0; next }
        !($1 in skip) { if (!($1 in wide)) { wide[$1] = 1; extra[++x] = $1 } }
        END {
            for (i = 1; i <= m; i++) {
                h = line[i]
                if (h !~ /^(#|[ \t]*$)/) {
                    dotted = sub(/^\./, "", h)
                    if (covered(h) || (!dotted && (h in wide))) continue
                }
                print line[i]
            }
            print ""; print "# Public VPN / proxy bypass list (HaGeZi), added by update-squid-blocklist.sh"
            for (i = 1; i <= x; i++) if (!covered(extra[i])) print "." extra[i]
        }' "$TMP" "$VPN_LIST" > "$MERGED" && [ -s "$MERGED" ]; then
        cat "$MERGED" > "$TMP"
    else
        log "Merging the VPN list failed, using our own list only"
    fi
fi

# Nothing changed -> no reload needed
if [ -f "$DEST" ] && cmp -s "$TMP" "$DEST"; then
    log "No change in blocklist ($(wc -l < "$DEST") entries)"
    exit 0
fi

# Backup current file, install new one
[ -f "$DEST" ] && cp -p "$DEST" "$BACKUP"
install -m 644 -o root -g root "$TMP" "$DEST"

# 2) Validate config, reload, check Squid is still running
if squid -k parse >/dev/null 2>&1 \
   && systemctl reload squid \
   && sleep 5 \
   && systemctl is-active --quiet squid; then
    log "Blocklist updated and Squid reloaded OK ($(wc -l < "$DEST") entries)"
    exit 0
fi

# 3) Rollback: restore old file and reload (restart if Squid died)
log "New blocklist failed, rolling back"
if [ -f "$BACKUP" ]; then
    cp -p "$BACKUP" "$DEST"
fi
systemctl reload squid 2>/dev/null || systemctl restart squid
sleep 5
if systemctl is-active --quiet squid; then
    log "Rollback OK, Squid running with previous blocklist"
else
    log "CRITICAL: Squid not running after rollback"
fi
exit 1
