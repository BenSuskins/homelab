#!/usr/bin/env bash
set -euo pipefail

spool=$(mktemp -d)
trap 'rm -rf -- "$spool"' EXIT
export HOMELAB_DEPLOY_METRICS_DIR="$spool"

ansible_status=0
ansible-playbook "$@" || ansible_status=$?

shopt -s nullglob
files=("$spool"/*.prom)
if (( ${#files[@]} )); then
    # Upload under a temporary name so Alloy only reads complete files.
    {
        echo 'cd /home/monitor/server-monitor/alloy/textfile'
        for file in "${files[@]}"; do
            name=${file##*/}
            temporary=".${name}.${spool##*/}"
            printf 'put "%s" "%s"\nrename "%s" "%s"\n' "$file" "$temporary" "$temporary" "$name"
        done
    } > "$spool/sftp.batch"

    if ! sftp -q -b "$spool/sftp.batch" \
        -i "$HOME/.ssh/homelab" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new \
        "monitor@192.168.0.203"; then
        echo "::warning::Could not publish Ansible results to Alloy"
    fi
fi

exit "$ansible_status"
