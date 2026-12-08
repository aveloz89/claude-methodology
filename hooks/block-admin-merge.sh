#!/bin/bash
# Bloquea gh pr merge --admin que bypasea branch protections.
#
# hooks.json lo registra SIN "if": el filtro "Bash(gh *)" es por prefijo y no
# ve "env gh pr merge --admin", ">/dev/null gh …", "GH_TOKEN=x gh …" ni
# "cd x && gh …". El script valida el comando completo y sale rápido si no
# menciona gh y merge.
LIB="${0%/*}/lib/guard-matching.sh"
[ -r "$LIB" ] || { echo "BLOCKED: block-admin-merge no operativo: falta hooks/lib/guard-matching.sh" >&2; exit 2; }
# shellcheck source=lib/guard-matching.sh
source "$LIB"
# Los guards de gh conservan el espacio como saneo de spans quoted (ver
# guard_sanitize en la lib): con "Q" cambiaría el conteo de tokens de
# GUARD_GH_PR_MERGE_RE.
guard_init "block-admin-merge" " " "gh merge"

# GUARD_GH_PR_MERGE_RE (lib) tolera hasta 2 tokens entre "gh"/"pr" y entre
# "pr"/"merge" — detecta "gh -R o/r pr merge --admin" y "gh pr -R o/r merge
# --admin" como la misma invocación real (#77 comentario 2, D3).
if echo "$SANITIZED_COMMAND" | grep -qE "${GUARD_ANCHOR}${GUARD_ENV_PREFIX}${GUARD_GH_PR_MERGE_RE}\b.*--admin"; then
  echo "BLOCKED: --admin bypasses branch protections. PRs must pass all required checks before merging." >&2
  exit 2
fi

exit 0
