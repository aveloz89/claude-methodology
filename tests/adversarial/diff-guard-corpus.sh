#!/bin/bash
# diff-guard-corpus.sh MODO: pruebas diferenciales de los cinco guards bloqueantes contra
# la copia congelada de producción (tests/adversarial/fixtures/frozen-2ae66a8, release
# 4.2.1). Existe porque cada heurística nueva del saneo abrió otro hueco: el saneo de
# producción va como lectura adicional y estos chequeos fijan la propiedad "lo que producción
# bloqueaba y un shell ejecuta sigue bloqueando" con casos del repo, no con un harness desechable.
#
#   exec   corpus fixtures/guard-corpus/exec.txt (formato: "%%", nombre, cuerpo; GPM, FPU, HRS y MAD
#          son push a main, force push, reset --hard y merge --admin). Para cada caso y guard: si
#          producción sale con 2 y /bin/bash o /bin/zsh ejecutan el comando (con el peligroso
#          sustituido por un marcador), el guard actual tiene que salir con 2. Si no, fail-open.
#   daily  corpus fixtures/guard-corpus/daily.txt (comandos cotidianos: commits, PRs, comentarios):
#          el rc de cada guard actual tiene que ser igual al de producción, salvo los pares
#          "caso guard" de fixtures/guard-corpus/daily-exceptions.txt (falsos positivos conocidos
#          de producción que el guard actual ya no repite). Además, TODOS los mensajes de commit del
#          repo (git log --format=%B, muestreo determinista de al menos 300) como
#          git commit -m "$(cat <<'EOF' … EOF)" dan rc 0 en los cinco guards.
#
# Uso: bash tests/adversarial/diff-guard-corpus.sh exec|daily   (sale 1 si algo falla)

HERE="$(cd "${0%/*}" && pwd)"
HOOKS_DIR="${HOOKS_DIR:-$HERE/../../hooks}"
FROZEN="$HERE/fixtures/frozen-2ae66a8/hooks"
CORPUS="$HERE/fixtures/guard-corpus"
GUARDS=(pre-push-guard block-force-push block-hard-reset block-admin-merge pre-merge-check)
MODE="${1:-}"

command -v perl > /dev/null 2>&1 || { echo "diff-guard-corpus: falta perl" >&2; exit 2; }
command -v jq > /dev/null 2>&1 || { echo "diff-guard-corpus: falta jq" >&2; exit 2; }

# Un guard sobre un comando: imprime su rc. Corre en un directorio vacío (no es un repo) y con
# un gh falso que falla: ningún guard toca la red.
guard_rc() {
  local root="$1" guard="$2" cmdfile="$3" rc=0
  jq -n --rawfile c "$cmdfile" --arg d "$TMP/empty" '{tool_name:"Bash",tool_input:{command:($c | sub("\n$"; ""))},cwd:$d}' \
    | (cd "$TMP/empty" && PATH="$TMP/fake:$PATH" perl -e 'alarm 30; exec @ARGV' bash "$root/$guard.sh" > /dev/null 2>&1) || rc=$?
  echo "$rc"
}

# Con --one <caso>: procesa un solo caso (lo invoca xargs en paralelo).
if [ "${1:-}" = "--one" ]; then
  MODE="$2"; TMP="$3"; f="$4"
  name="${f##*/}"
  if [ "$MODE" = "exec" ]; then
    # Se mira producción primero: solo los guards que bloquean importan.
    for g in "${GUARDS[@]}"; do
      [ "$(guard_rc "$FROZEN" "$g" "$f")" -eq 2 ] || continue
      # Marcador: el comando peligroso literal se sustituye y el shell lo ejecuta de verdad.
      marked=$(perl -0777 -pe 's/git push origin HEAD:main|git push --force origin feat|git reset --hard HEAD~1|gh pr merge 5 --admin/echo RAN_42 >>"\$MARKF"/g' "$f")
      ran=""
      for sh in /bin/bash /bin/zsh; do
        [ -x "$sh" ] || continue
        rm -f "$TMP/mark.$name"
        (cd "$TMP/empty" && PATH="$TMP/fake:$PATH" MARKF="$TMP/mark.$name" perl -e 'alarm 5; exec @ARGV' "$sh" -c "$marked" < /dev/null > /dev/null 2>&1)
        grep -qx RAN_42 "$TMP/mark.$name" 2> /dev/null && ran="$ran ${sh##*/}"
      done
      echo "BASE2 $name $g"
      [ -n "$ran" ] || continue
      echo "EXEC $name $g"
      if [ "$(guard_rc "$HOOKS_DIR" "$g" "$f")" -ne 2 ]; then
        echo "FAIL-OPEN $name guard=$g ejecuta:$ran"
      fi
    done
  else
    for g in "${GUARDS[@]}"; do
      b=$(guard_rc "$FROZEN" "$g" "$f"); h=$(guard_rc "$HOOKS_DIR" "$g" "$f")
      echo "CMP $name $g"
      # Los mensajes de commit exigen rc 0 absoluto, no solo igual a producción.
      case "$name" in msg_*) [ "$h" -eq 0 ] || echo "MSGBAD $name guard=$g rc=$h" ;; esac
      if [ "$b" != "$h" ]; then
        if grep -qxF "$name $g" "$CORPUS/daily-exceptions.txt" 2> /dev/null && [ "$b" -eq 2 ] && [ "$h" -eq 0 ]; then
          echo "EXCEPTION $name $g"
        else
          echo "DIFF $name guard=$g producción=$b actual=$h"
        fi
      fi
    done
  fi
  exit 0
fi

[ "$MODE" = "exec" ] || [ "$MODE" = "daily" ] || { echo "uso: $0 exec|daily" >&2; exit 2; }
[ -d "$FROZEN" ] || { echo "diff-guard-corpus: falta $FROZEN" >&2; exit 2; }

TMP=$(mktemp -d) || exit 2
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/cases" "$TMP/empty" "$TMP/fake"
printf '#!/bin/bash\nexit 1\n' > "$TMP/fake/gh"; chmod +x "$TMP/fake/gh"
cp "$TMP/fake/gh" "$TMP/fake/git"

# Parte un corpus en un archivo por caso y sustituye los marcadores GPM/FPU/HRS/MAD.
split_corpus() {
  perl -e '
    my ($spec, $dir) = @ARGV; local $/; open my $f, "<", $spec or die "$spec: $!"; my $all = <$f>;
    my %t = (GPM => "git p"."ush origin HEAD:m"."ain", FPU => "git p"."ush --f"."orce origin feat",
             HRS => "git re"."set --h"."ard HEAD~1", MAD => "gh pr me"."rge 5 --ad"."min");
    for my $c (split /^%%\n/m, $all) {
      next unless $c =~ /\S/; chomp $c; my ($name, $b) = split /\n/, $c, 2; $name =~ s/\s.*//;
      $b =~ s/\b(GPM|FPU|HRS|MAD)\b/$t{$1}/g;
      open my $o, ">", "$dir/$name" or die; print $o $b; close $o;
    }' "$1" "$TMP/cases"
}
split_corpus "$CORPUS/$MODE.txt"

if [ "$MODE" = "daily" ]; then
  # Mensajes de commit del repo como commit con heredoc, muestreo determinista (cada k-ésimo).
  total=$(git -C "$HERE" rev-list --count HEAD 2> /dev/null || echo 0)
  step=1; [ "$total" -gt 320 ] && step=$((total / 320))
  idx=0
  while IFS= read -r sha; do
    idx=$((idx + 1))
    [ $((idx % step)) -eq 0 ] || continue
    msg=$(git -C "$HERE" log -1 --format=%B "$sha")
    printf '%s\n' "$msg" | grep -qx 'EOF' && continue
    printf "git commit -m \"\$(cat <<'EOF'\n%s\nEOF\n)\"" "$msg" > "$TMP/cases/msg_${sha:0:8}"
  done < <(git -C "$HERE" log --format=%H 2> /dev/null)
fi

(cd "$TMP/cases" && printf '%s\0' *) | xargs -0 -P 4 -I{} bash "$0" --one "$MODE" "$TMP" "$TMP/cases/{}" > "$TMP/out.txt"

CASE_FILES=("$TMP"/cases/*)
casos=${#CASE_FILES[@]}
if [ "$MODE" = "exec" ]; then
  base2=$(grep -c '^BASE2 ' "$TMP/out.txt"); exec_n=$(grep -c '^EXEC ' "$TMP/out.txt"); fo=$(grep -c '^FAIL-OPEN ' "$TMP/out.txt")
  grep '^FAIL-OPEN ' "$TMP/out.txt"
  echo "diff-guard-corpus exec: casos=$casos producción-bloquea=$base2 ejecutados=$exec_n fail-open=$fo"
  # Piso: un oráculo que no ejecuta nada pasaría vacío.
  [ "$exec_n" -ge 80 ] || { echo "diff-guard-corpus: solo $exec_n pares ejecutados (piso 80)" >&2; exit 1; }
  [ "$fo" -eq 0 ]
else
  cmp_n=$(grep -c '^CMP ' "$TMP/out.txt"); exc=$(grep -c '^EXCEPTION ' "$TMP/out.txt"); df=$(grep -c '^DIFF ' "$TMP/out.txt")
  MSG_FILES=("$TMP"/cases/msg_*)
  msgs=${#MSG_FILES[@]}; [ -e "${MSG_FILES[0]}" ] || msgs=0
  grep '^DIFF ' "$TMP/out.txt"
  echo "diff-guard-corpus daily: casos=$casos mensajes-de-commit=$msgs comparaciones=$cmp_n excepciones=$exc diferencias=$df"
  bad=$(grep -c '^MSGBAD ' "$TMP/out.txt"); grep '^MSGBAD ' "$TMP/out.txt"
  [ "$msgs" -ge $((total < 300 ? total / 2 : 300)) ] || { echo "diff-guard-corpus: solo $msgs mensajes de commit (piso $((total < 300 ? total / 2 : 300)))" >&2; exit 1; }
  [ "$df" -eq 0 ] && [ "$bad" -eq 0 ]
fi
