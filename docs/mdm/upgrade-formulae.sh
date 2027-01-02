#!/bin/bash
# Refresh Homebrew, upgrade formulae and print the updated inventory as JSON.
set -euo pipefail

/opt/homebrew/bin/brew as-brew-user update
/opt/homebrew/bin/brew as-brew-user upgrade --yes --formula
/opt/homebrew/bin/brew as-brew-user info --json=v2 --installed
