#!/usr/bin/env bash
# fake-terraform.sh — stand-in for `terraform` when it is not installed, so the
# tf.sh wrapper's command routing and guards can be exercised. Echoes the
# subcommand and any -chdir so tests can assert on them.
set -euo pipefail
echo "fake-terraform: $*"
exit 0
