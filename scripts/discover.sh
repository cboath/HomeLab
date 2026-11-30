#!/usr/bin/env bash
# Lists Raspberry Pis on your LAN by MAC address vendor prefix.
# Run from your Mac:  ./scripts/discover.sh 192.168.1
# (the argument is the first three octets of your LAN; defaults to 192.168.1)
set -euo pipefail

subnet="${1:-192.168.1}"

echo "Pinging ${subnet}.1-254 to fill the ARP table..."
for i in $(seq 1 254); do
  ping -c 1 -t 1 "${subnet}.${i}" >/dev/null 2>&1 &
done
wait

# Raspberry Pi Foundation / Raspberry Pi Trading OUIs
pi_ouis="b8:27:eb dc:a6:32 e4:5f:01 28:cd:c1 d8:3a:dd 2c:cf:67 88:a2:9e"

echo
printf "%-16s %-18s %s\n" "IP" "MAC" "HOSTNAME"
arp -an | while read -r _ ip _ mac _; do
  ip="${ip//[()]/}"
  # macOS drops leading zeros ("e4:5f:1"); pad each octet back to two digits
  mac_norm=$(echo "$mac" | awk -F: '{for(i=1;i<=NF;i++) printf "%s%02s", (i>1?":":""), $i}' | tr ' ' '0')
  oui="${mac_norm:0:8}"
  if [[ " $pi_ouis " == *" $oui "* ]]; then
    host=$(dig +short -x "$ip" 2>/dev/null | head -1)
    printf "%-16s %-18s %s\n" "$ip" "$mac_norm" "${host:-?}"
  fi
done
