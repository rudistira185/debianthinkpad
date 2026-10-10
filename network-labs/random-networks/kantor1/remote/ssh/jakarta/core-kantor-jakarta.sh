#!/bin/bash

KEY="jakarta-keys/id_ed25519"
USER="core-kantor-jakarta"
PORT="10100"

IPS=(
    "10.10.10.100"
    "10.80.80.100"
)

for IP in "${IPS[@]}"; do
    if nc -z -w 2 "$IP" "$PORT" 2>/dev/null; then
        echo "Menghubungkan ke $IP"
        exec ssh -i "$KEY" "$USER@$IP" -p "$PORT"
    fi
done

echo "Semua IP tidak dapat diakses"
exit 1
