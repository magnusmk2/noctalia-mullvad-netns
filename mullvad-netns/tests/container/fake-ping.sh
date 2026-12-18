#!/bin/sh
# Stub ping: logs argv and prints a fixed reply, 3x the last octet ms.
echo "ping $*" >> /tmp/mv-argv.log
ip=$(for a; do :; done; echo "$a"); o=${ip##*.}
echo "64 bytes from $ip: icmp_seq=1 ttl=57 time=$((o*3)).4 ms"
