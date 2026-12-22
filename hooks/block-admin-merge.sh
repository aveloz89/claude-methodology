#!/bin/bash
# Bloquea gh pr merge --admin que bypasea branch protections.
#
# hooks.json lo registra SIN "if": el filtro "Bash(gh *)" es por prefijo y no
# ve "env gh pr merge --admin", ">/dev/null gh …", "GH_TOKEN=x gh …" ni
# "cd x && gh …". El script valida el comando completo: lo sanea (un perl por
# lectura, ~20 ms medidos) y sale 0 si el texto no trae "gh … pr … merge … --admin"
# en posición de comando. No hay salida temprana sobre el texto crudo: "g\h", "g''h"
# o "mer\ge" no contienen la palabra y aun así ejecutan el merge.
LIB="${0%/*}/lib/guard-matching.sh"
[ -r "$LIB" ] || { echo "BLOCKED: block-admin-merge no operativo: falta hooks/lib/guard-matching.sh" >&2; exit 2; }
# Una lib vacía o cortada no aborta el "source" y deja funciones sin definir: el
# guard llegaría a "exit 0". Se comprueban las que este guard usa.
# shellcheck source=lib/guard-matching.sh
source "$LIB" && declare -F guard_init guard_lax_normalize guard_frozen_mentions > /dev/null \
  || { echo "BLOCKED: block-admin-merge no operativo: hooks/lib/guard-matching.sh está vacía o incompleta" >&2; exit 2; }
# Los guards de gh conservan el espacio como saneo de spans quoted (ver
# guard_sanitize en la lib): con "Q" cambiaría el conteo de tokens de
# GUARD_GH_PR_MERGE_RE.
guard_init "block-admin-merge" " " "gh merge"

# GUARD_GH_PR_MERGE_RE (lib) tolera hasta 2 tokens entre "gh"/"pr" y entre
# "pr"/"merge" — detecta "gh -R o/r pr merge --admin" y "gh pr -R o/r merge
# --admin" como la misma invocación real (#77 comentario 2, D3).
# Segunda condición sin ancla, sobre todas las lecturas del saneo (la principal, las alternativas del
# modo duda y la legacy de 2ae66a8): "gtimeout 120 gh …", "sudo -g staff gh …" y ">\"o\" gh …" (el
# saneo deja ">  gh" y la redirección toma "gh" como destino) no anclan pero el shell los ejecuta, y
# el escáner puede esconder la línea de un merge sin declararse dudoso. Como en 2ae66a8, un comentario
# o un string que mencionan "gh pr merge --admin" también bloquean. Además se mira el saneo de 2ae66a8
# sin cambios (guard_sanitize_frozen): la normalización de "&>" de la legacy parte "-R&>/dev/null" en dos
# tokens y saca el merge de la tolerancia de 2 tokens del patrón. Si esa lectura no se obtiene (alarma agotada,
# perl ausente) cuenta la búsqueda laxa de gh, merge y admin sobre el crudo normalizado, no la regex sobre el crudo.
if echo "$SANITIZED_COMMAND" | grep -qE "${GUARD_ANCHOR}${GUARD_ENV_PREFIX}${GUARD_GH_PR_MERGE_RE}\b.*--admin" \
  || echo "$SANITIZED_COMMAND" | grep -qE "${GUARD_GH_PR_MERGE_RE}\b.*--admin" \
  || guard_frozen_mentions "$COMMAND" "${GUARD_GH_PR_MERGE_RE}\b.*--admin" gh merge admin; then
  echo "BLOCKED: --admin bypasses branch protections. PRs must pass all required checks before merging." >&2
  exit 2
fi

exit 0
