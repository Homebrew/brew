#!/bin/bash
# Install missing software from the managed Brewfile and verify the result.
set -euo pipefail

test -x /opt/homebrew/bin/brew
test -r /Library/Management/Homebrew/Brewfile
/opt/homebrew/bin/brew as-brew-user update
/opt/homebrew/bin/brew as-brew-user bundle check --install \
  --no-upgrade --file=/Library/Management/Homebrew/Brewfile
