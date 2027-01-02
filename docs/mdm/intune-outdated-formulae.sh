#!/bin/bash
# Print the number of outdated formulae for an Intune integer attribute.
set -euo pipefail

count=$(/opt/homebrew/bin/brew as-brew-user outdated --formula --json=v2 |
  /usr/bin/plutil -extract formulae raw -expect array -)
printf '%s\n' "${count}"
