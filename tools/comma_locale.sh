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
  name=tr_TR.UTF-8
  built=$(mktemp -d)
  trap 'rm -rf "$built"' EXIT
  # localedef exits 1 when it has only warned, so the files it wrote decide.
  # The locale program is not asked about them: it has failed to load a
  # locale that the command's own process then loaded.
  said=$(env -u LOCPATH localedef -i tr_TR -f UTF-8 "$built/$name" 2>&1) || said="$said (exit $?)"
  if [ ! -f "$built/$name/LC_NUMERIC" ]; then
    echo "skip - with a decimal comma: the system has no such locale, and localedef built none: ${said:-it said nothing}"
    exit 0
  fi
  export LOCPATH=$built
fi

echo "======== again, in $name ========"
OMNI_DECIMAL_POINT=, LC_ALL=$name "$@"
