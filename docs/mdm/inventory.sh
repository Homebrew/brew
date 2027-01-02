#!/bin/bash
# Save Homebrew inventory, updates and configuration in a private directory.
set -euo pipefail
umask 077
cd "$(/usr/bin/mktemp -d /var/tmp/homebrew-report.XXXXXX)"
pwd
/bin/date -u '+%Y-%m-%dT%H:%M:%SZ' >collected-at.txt
brew info --json=v2 --installed \
  >homebrew-inventory.json 2>homebrew-inventory.stderr
brew outdated --json=v2 \
  >homebrew-outdated.json 2>homebrew-outdated.stderr
brew config >homebrew-config.txt 2>homebrew-config.stderr
