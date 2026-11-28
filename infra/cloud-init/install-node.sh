#!/usr/bin/env bash
set -euo pipefail
umask 022

node_version=22.23.5
node_sha256=cdeb8670a0c81f51b4dc4ac61919f9b1ad917b304bf8221eb939570663d240f8
node_dir=/opt/checkout-node
archive="node-v$node_version-linux-x64.tar.xz"
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

if [ ! -x "$node_dir/bin/node" ] || [ "$("$node_dir/bin/node" --version)" != "v$node_version" ]; then
    curl --proto '=https' --tlsv1.2 --fail --silent --show-error --retry 5 \
         "https://nodejs.org/dist/v$node_version/$archive" -o "$workdir/$archive"
    (cd "$workdir" && printf '%s  %s\n' "$node_sha256" "$archive" | sha256sum --check --status)
    install -d -m 0755 "$node_dir"
    tar -xJf "$workdir/$archive" -C "$node_dir" --strip-components=1
fi

export PATH="$node_dir/bin:$PATH"
cd /opt/checkout
npm ci --omit=dev --ignore-scripts --no-audit --no-fund --fetch-retries=5
