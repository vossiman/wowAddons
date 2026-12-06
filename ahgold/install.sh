#!/usr/bin/env bash
# Links the AHGold addon into the game and installs an hourly user timer that refreshes its data.
# Remove with: systemctl --user disable --now ahgold.timer ahgold-auctionator.timer
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
addons="${AHGOLD_ADDONS:-$HOME/Games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns}"
# The timer units run from another directory, so they need the absolute path.
addons="$(realpath -m "$addons")"
units="$HOME/.config/systemd/user"

if [[ -e "$addons/AHGold" && ! -L "$addons/AHGold" ]]; then
    echo "Move the existing $addons/AHGold aside before installing the link." >&2
    exit 1
fi
ln -sfnT "$repo/AHGold" "$addons/AHGold"
data="${AHGOLD_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/ahgold}"
data="$(realpath -m "$data")"
mkdir -p "$units"
cat > "$units/ahgold.service" <<EOF
[Unit]
Description=Refresh WoW Forever auction data for the AHGold addon

[Service]
Type=oneshot
Environment="AHGOLD_ADDONS=$addons"
Environment="AHGOLD_DATA=$data"
ExecStart=/usr/bin/python3 "$repo/ahgold/ahgold.py" collect
ExecStart=/usr/bin/python3 "$repo/ahgold/ahgold.py" export
EOF
cat > "$units/ahgold.timer" <<EOF
[Unit]
Description=Hourly auction data refresh for AHGold

[Timer]
OnCalendar=*:32
Persistent=true

[Install]
# default.target as well: on a machine whose home is unlocked only at login, the user manager starts before
# the unit files are readable, and the login hook that reloads it starts default.target, not timers.target.
WantedBy=timers.target default.target
EOF
cat > "$units/ahgold-auctionator.service" <<EOF
[Unit]
Description=Archive changed Auctionator price caches

[Service]
Type=oneshot
Environment="AHGOLD_ADDONS=$addons"
Environment="AHGOLD_DATA=$data"
ExecStart=/usr/bin/python3 "$repo/ahgold/ahgold.py" auctionator-snapshot
EOF
cat > "$units/ahgold-auctionator.timer" <<EOF
[Unit]
Description=Check for newly saved Auctionator prices

[Timer]
OnStartupSec=10s
OnUnitInactiveSec=1min
AccuracySec=5s

[Install]
# default.target as well: on a machine whose home is unlocked only at login, the user manager starts before
# the unit files are readable, and the login hook that reloads it starts default.target, not timers.target.
WantedBy=timers.target default.target
EOF
systemctl --user daemon-reload
# reenable: a changed [Install] section only takes effect when the links are made again.
systemctl --user reenable ahgold.timer ahgold-auctionator.timer
systemctl --user start ahgold.timer ahgold-auctionator.timer
python3 "$repo/ahgold/ahgold.py" export
echo "AHGold linked from $repo/AHGold, timer runs at minute 32 of every hour."
