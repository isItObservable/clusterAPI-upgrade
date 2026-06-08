#!/usr/bin/env bash
# fake-ansible-playbook.sh — stand-in for ansible-playbook used when Ansible is
# not installed. --syntax-check returns 0; other invocations echo their args so
# run.sh's argument assembly can be asserted.
set -euo pipefail
for a in "$@"; do
    if [[ "$a" == "--syntax-check" ]]; then
        echo "playbook: syntax OK (stub)"
        exit 0
    fi
done
echo "fake-ansible-playbook args: $*"
exit 0
