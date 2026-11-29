#!/bin/sh
set -eu

# Read the Docker VM's network namespace through /proc/1, not the exporter's namespace.
directory=/tmp/practice6-node
mkdir -p "$directory"
update_network() {
    awk '
        NR > 2 && NF >= 17 {
            device = $1
            sub(/:$/, "", device)
            for (i = 2; i <= 17; i++) {
                printf "node_network_%s_total{device=\"%s\"} %s\n", field[i], device, $i
            }
        }
        BEGIN {
            split("unused receive_bytes receive_packets receive_errs receive_drop receive_fifo receive_frame receive_compressed receive_multicast transmit_bytes transmit_packets transmit_errs transmit_drop transmit_fifo transmit_colls transmit_carrier transmit_compressed", field)
        }
    ' /host/proc/1/net/dev > "$directory/.network.tmp"
    mv "$directory/.network.tmp" "$directory/network.prom"
}
update_network
(
    while sleep 10; do update_network; done
) &
exec /bin/node_exporter --collector.textfile.directory="$directory" --no-collector.netdev "$@"
