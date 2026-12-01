#!/usr/bin/env bash
# Links the AHGold addon into the game and installs an hourly user timer that refreshes its data.
# Remove with: systemctl --user disable --now ahgold.timer
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
addons="${AHGOLD_ADDONS:-$HOME/Games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns}"
units="$HOME/.config/systemd/user"

ln -sfn "$repo/AHGold" "$addons/AHGold"
mkdir -p "$units"
cat > "$units/ahgold.service" <<EOF
[Unit]
Description=Refresh WoW Forever auction data for the AHGold addon

[Service]
Type=oneshot
Environment="AHGOLD_ADDONS=$addons"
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
WantedBy=timers.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now ahgold.timer
python3 "$repo/ahgold/ahgold.py" export
echo "AHGold linked from $repo/AHGold, timer runs at minute 32 of every hour."
