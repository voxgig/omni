#!/usr/bin/env bash
# comma_locale.sh <command...>: runs it in a locale whose decimal point is
# a comma and whose letter case is not ASCII's: tr_TR.UTF-8, or else the
# first of a few with a comma. A system that has none builds tr_TR.UTF-8
# for the run; one that cannot skips the command, saying so.
#
# OMNI_DECIMAL_POINT tells the command which decimal point to expect, so a
# locale that did not load fails its run and does not pass for the C one.
#
# OMNI_BYTE_LOCALE names a locale of one byte a character, tr_TR.ISO-8859-9,
# for a test to adopt for as long as it needs one. It is built with the
# other where the system lacks either, and is empty where there is none.
set -euo pipefail

comma() { [ "$(LC_ALL="$1" locale decimal_point 2>/dev/null)" = "," ]; }

name=
for try in tr_TR.UTF-8 de_DE.UTF-8 fr_FR.UTF-8; do
  if comma "$try"; then
    name=$try
    break
  fi
done

byte=tr_TR.ISO-8859-9
if [ -z "$name" ] || [ "$(LC_ALL=$byte locale charmap 2>/dev/null)" != "ISO-8859-9" ]; then
  built=$(mktemp -d)
  trap 'rm -rf "$built"' EXIT
  # localedef exits 1 when it has only warned, so the files it wrote decide.
  # The locale program is not asked about them: it has failed to load a
  # locale that the command's own process then loaded.
  said=$(env -u LOCPATH localedef -i tr_TR -f UTF-8 "$built/tr_TR.UTF-8" 2>&1) || said="$said (exit $?)"
  saidbyte=$(env -u LOCPATH localedef -i tr_TR -f ISO-8859-9 "$built/$byte" 2>&1) || saidbyte="$saidbyte (exit $?)"
  # With LOCPATH set, the system's archive of locales is not read, so the
  # run takes both from the one folder.
  if [ -f "$built/tr_TR.UTF-8/LC_NUMERIC" ]; then
    name=tr_TR.UTF-8
    export LOCPATH=$built
  elif [ -z "$name" ]; then
    echo "skip - with a decimal comma: the system has no such locale, and localedef built none: ${said:-it said nothing}"
    exit 0
  fi
  if [ "${LOCPATH:-}" != "$built" ] || [ ! -f "$built/$byte/LC_CTYPE" ]; then
    echo "no locale of one byte a character: the system has none, and localedef gave none: ${saidbyte:-it said nothing}"
    byte=
  fi
fi

echo "======== again, in $name ========"
OMNI_DECIMAL_POINT=, OMNI_BYTE_LOCALE=$byte LC_ALL=$name "$@"
