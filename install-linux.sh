#!/usr/bin/env bash
# At every boot on a Steam Deck: pull the latest lists, then run block.py as root.
# Usage: sudo bash install-steamdeck.sh
set -euo pipefail

URL=https://github.com/CalmApe/hostsy.git
DEST=/opt/hostsy
UNIT=/etc/systemd/system/hostsy.service
KEEP=/etc/atomic-update.conf.d/hostsy.conf

[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
/usr/bin/python3 -c 'import tomllib' ||
    { echo "Python 3.11+ is needed. Update SteamOS." >&2; exit 1; }

# Root keeps its own clone, so your user account cannot change what root runs.
install -d -m 755 "$DEST"
[[ -d $DEST/repo/.git ]] || git clone "$URL" "$DEST/repo"
git -C "$DEST/repo" remote set-url origin "$URL"

cat > "$DEST/run.sh" <<RUN_END
#!/usr/bin/env bash
cd $DEST/repo || exit 1

# Block right away with the lists already here (also works offline).
/usr/bin/python3 block.py

# The network may need a while after boot, so try several times.
for attempt in {1..12}; do
    if timeout 60 git fetch --quiet origin; then
        git reset --hard --quiet '@{upstream}' || exit 1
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
printf '%s\n' "$UNIT" /etc/systemd/system/multi-user.target.wants/hostsy.service "$KEEP" > "$KEEP"

systemctl daemon-reload
systemctl enable hostsy.service
systemctl restart hostsy.service || true
journalctl -u hostsy.service -b --no-pager -n 20
