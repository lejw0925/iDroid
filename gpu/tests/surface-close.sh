# SPDX-License-Identifier: GPL-3.0-or-later

# Run through scripts/test-gpu.sh --script. Each guest exits with an IOSurface texture
# still in its context. The host must close all contexts and reclaim their surface blocks.
set -eu
host_start
trap host_stop EXIT

for guest in 1 2 3; do
    "$IK" --root "$ROOT" --scratch "$T/s0" --panel-port 0 --gpu "$SOCKET" \
        /usr/local/bin/metalfetch 256 256 80 2 2 0 1 1 > "surface-close-$guest.log" 2>&1
    grep -q '^done$' "surface-close-$guest.log"
done

for poll in 1 2 3 4 5 6 7 8 9 10; do
    closed=$(grep -Ec 'context [0-9]+ closed' test-host.log || true)
    [ "$closed" -ge 3 ] && break
    sleep 0.2
done
[ "$closed" -eq 3 ]
[ "$(grep -c 'in place,.* KiB at ' test-host.log)" -eq 3 ]
if grep -E 'surface .*the release of its block|context .*its close was answered' test-host.log; then
    exit 1
fi
echo "Three surface contexts closed and their blocks released."
