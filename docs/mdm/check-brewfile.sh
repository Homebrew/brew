#!/bin/bash
# Check that the software in the managed Brewfile is installed.
set -euo pipefail

test -x /opt/homebrew/bin/brew
test -r /Library/Management/Homebrew/Brewfile
/opt/homebrew/bin/brew as-brew-user bundle check \
  --no-upgrade --file=/Library/Management/Homebrew/Brewfile
