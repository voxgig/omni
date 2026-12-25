#!/usr/bin/env bash
# comma_locale.sh <command...>: runs it in a locale whose decimal point is
# a comma and whose letter case is not ASCII's: tr_TR.UTF-8, or else the
# first of a few with a comma. A system that has none builds tr_TR.UTF-8
# for the run; one that cannot skips the command, saying so.
#
# OMNI_DECIMAL_POINT tells the command which decimal point to expect, so a
# locale that did not load fails its run and does not pass for the C one.
set -euo pipefail

comma() { [ "$(LC_ALL="$1" locale decimal_point 2>/dev/null)" = "," ]; }

name=
for try in tr_TR.UTF-8 de_DE.UTF-8 fr_FR.UTF-8; do
  if comma "$try"; then
    name=$try
    break
  fi
done

if [ -z "$name" ]; then
  LOCPATH=$(mktemp -d)
  trap 'rm -rf "$LOCPATH"' EXIT
  export LOCPATH
  said=$(localedef -i tr_TR -f UTF-8 "$LOCPATH/tr_TR.UTF-8" 2>&1) || true
  if ! comma tr_TR.UTF-8; then
    echo "skip - with a decimal comma: the system has no such locale, and building one failed: $said"
    exit 0
  fi
  name=tr_TR.UTF-8
fi

echo "======== again, in $name ========"
OMNI_DECIMAL_POINT=, LC_ALL=$name "$@"
