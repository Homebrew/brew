#!/bin/bash
# Report the outdated formula count or "unknown" to a Jamf extension attribute.
set -o pipefail

if count=$(/opt/homebrew/bin/brew as-brew-user outdated --formula --json=v2 |
  /usr/bin/plutil -extract formulae raw -expect array -)
then
  printf '<result>%s</result>\n' "${count}"
else
  printf '<result>unknown</result>\n'
fi
