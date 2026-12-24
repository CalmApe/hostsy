#!/usr/bin/env bash
# At every boot on a Steam Deck: pull the latest lists, then run block.py as root.
# Usage: sudo bash install-steamdeck.sh <git-repo-url>
set -euo pipefail

DEST=/opt/hostsy
UNIT=/etc/systemd/system/hostsy.service
KEEP=/etc/atomic-update.conf.d/hostsy.conf

[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
[[ $# -eq 1 ]] || { echo "Usage: sudo bash $0 <git-repo-url>" >&2; exit 1; }
URL=$1
/usr/bin/python3 -c 'import tomllib' ||
    { echo "Python 3.11+ is needed. Update SteamOS." >&2; exit 1; }
install -d -m 755 "$DEST"

# Git over SSH uses its own key, stored next to the program.
export GIT_SSH_COMMAND="ssh -i $DEST/deploy_key -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$DEST/known_hosts"
export GIT_TERMINAL_PROMPT=0
if [[ ($URL == ssh://* || $URL == *@*:*) && ! -f $DEST/deploy_key ]]; then
    ssh-keygen -q -t ed25519 -N "" -C hostsy-steamdeck -f "$DEST/deploy_key"
fi

# Root keeps its own clone, so your user account cannot change what root runs.
if [[ -d $DEST/repo/.git ]]; then
    git -C "$DEST/repo" remote set-url origin "$URL"
elif ! git clone "$URL" "$DEST/repo"; then
    echo "Clone failed." >&2
    if [[ -f $DEST/deploy_key.pub ]]; then
        echo "Add this as a READ-ONLY deploy key to the repository, then run again:" >&2
        cat "$DEST/deploy_key.pub" >&2
    fi
    exit 1
fi

cat > "$DEST/run.sh" <<RUN_END
#!/usr/bin/env bash
export GIT_SSH_COMMAND="$GIT_SSH_COMMAND"
export GIT_TERMINAL_PROMPT=0
cd $DEST/repo || exit 1

# Block right away with the lists already here (also works offline).
/usr/bin/python3 block.py

# The network may need a while after boot, so try several times.
for attempt in {1..12}; do
    if timeout 60 git fetch --quiet origin; then
        git reset --hard --quiet '@{upstream}' || exit 1
        echo "Now at \$(git log -1 --format='%h %s')"
        exec /usr/bin/python3 block.py
    fi
    sleep 10
done
echo "Could not pull, kept the previous lists." >&2
exit 1
RUN_END
chmod 755 "$DEST/run.sh"

cat > "$UNIT" <<UNIT_END
[Unit]
Description=Update and apply the hosts block lists
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$DEST/run.sh

[Install]
WantedBy=multi-user.target
UNIT_END

# Keep the service when SteamOS updates.
mkdir -p "$(dirname "$KEEP")"
cat > "$KEEP" <<KEEP_END
$UNIT
/etc/systemd/system/multi-user.target.wants/hostsy.service
$KEEP
KEEP_END

systemctl daemon-reload
systemctl enable hostsy.service
systemctl restart hostsy.service || true
journalctl -u hostsy.service -b --no-pager -n 20
