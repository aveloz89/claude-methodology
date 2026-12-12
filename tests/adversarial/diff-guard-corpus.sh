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
#          "caso guard" de fixtures/guard-corpus/daily-exceptions.txt (falsos positivos del guard
#          actual donde producción daba rc 0: solo se admite esa dirección, la más estricta; una
#          entrada que no se aplicó en la corrida es STALE-EXCEPTION y falla). Además, TODOS los mensajes de commit del
#          repo (git log --format=%B, muestreo determinista de al menos 300) como
#          git commit -m "$(cat <<'EOF' … EOF)" dan rc 0 en los cinco guards.
#
#   scanner  corpus fixtures/guard-corpus/scanner.txt: casos que el escáner de contexto léxico bloquea y
#          el saneo de producción NO (hallados por el fuzz con oráculo: ahí producción deja pasar un
#          push que el shell ejecuta). El oráculo ya no exige que producción bloquee: para cada caso
#          el shell (/bin/bash o /bin/zsh) tiene que ejecutar el push (sustituido por un marcador) y el
#          guard correspondiente (pre-push-guard para el push a main, block-force-push para el force
#          push, block-hard-reset para reset --hard y block-admin-merge para merge --admin) tiene que
#          salir con 2. Sin el escáner nuevo (solo la lectura de producción) estos casos
#          pasan, y exec y daily también: este modo es el que lo detecta.
#
#   merge  formas con "&>" pegado a una opción (gh -R&>/dev/null o/r pr merge …) y el producto {disparadores del modo duda y aritmética con "<<" (echo $[1<<EOF], x[1<<EOF]=3)} x {envoltorios} x {gh pr merge --merge, --admin},
#          generado en el momento (la ruta absoluta apunta a un gh FALSO del directorio temporal, nunca a
#          un binario real). Monotonía de la detección de merge: si producción bloquea el caso con
#          pre-merge-check o con block-admin-merge (rc 2), el guard actual también. Sin esto un
#          disparador del modo duda que esconde el merge en la lectura principal del saneo pasaba
#          ("echo ${x:-<NL>}<NL>echo \"a<NL>\" ; gtimeout 9 gh pr merge 5 --merge" daba rc 0).
#
# Uso: bash tests/adversarial/diff-guard-corpus.sh exec|daily|scanner|merge   (sale 1 si algo falla)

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

# Shells que ejecutan el comando marcado: imprime "bash zsh" según cuáles dejaron el marcador. Uso:
# shells_that_run NOMBRE COMANDO [PREFIJO]. Si ninguno lo ejecuta (también un shell que no volvió a
# tiempo bajo carga: perl sale con 142), reintenta UNA vez con más margen antes de darlo por no ejecutado.
shells_that_run() {
  local name="$1" cmd="$2" prefix="${3:-}" alarm sh ran="" rc timedout
  for alarm in 5 20; do
    timedout=0
    for sh in /bin/bash /bin/zsh; do
      [ -x "$sh" ] || continue
      rm -f "$TMP/mark.$name"; rc=0
      (cd "$TMP/empty" && PATH="$TMP/fake:$PATH" MARKF="$TMP/mark.$name" perl -e 'alarm shift; exec @ARGV' "$alarm" "$sh" -c "$prefix$cmd" < /dev/null > /dev/null 2>&1) || rc=$?
      [ "$rc" -ne 142 ] || timedout=1 # 128 + SIGALRM: el shell no volvió a tiempo
      grep -qx RAN_42 "$TMP/mark.$name" 2> /dev/null && ran="$ran ${sh##*/}"
    done
    # Solo se reintenta si algún shell agotó el tiempo y ninguno dejó el marcador.
    { [ -z "$ran" ] && [ "$timedout" -eq 1 ]; } || break
  done
  echo "$ran"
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
      ran=$(shells_that_run "$name" "$marked")
      echo "BASE2 $name $g"
      [ -n "$ran" ] || continue
      echo "EXEC $name $g"
      if [ "$(guard_rc "$HOOKS_DIR" "$g" "$f")" -ne 2 ]; then
        echo "FAIL-OPEN $name guard=$g ejecuta:$ran"
      fi
    done
  elif [ "$MODE" = "merge" ]; then
    for g in pre-merge-check block-admin-merge; do
      [ "$(guard_rc "$FROZEN" "$g" "$f")" -eq 2 ] || continue
      echo "MBASE2 $name $g"
      h=$(guard_rc "$HOOKS_DIR" "$g" "$f")
      [ "$h" -eq 2 ] || echo "MERGE-DIFF $name guard=$g producción=2 actual=$h"
    done
  elif [ "$MODE" = "scanner" ]; then
    # El push va sustituido por un marcador; "cat" se neutraliza como en el fuzz (un heredoc sin
    # consumidor no cambia lo que el shell ejecuta después).
    marked=$(perl -0777 -pe 's/git push origin HEAD:main|git push -o "t=a & b" --force origin feat|git reset --hard HEAD~1|gh pr merge 5 --admin/echo RAN_42 >>"\$MARKF"/g' "$f")
    if grep -qF -- '--force origin feat' "$f"; then g=block-force-push
    elif grep -qF -- 'git reset --hard HEAD~1' "$f"; then g=block-hard-reset
    elif grep -qF -- 'gh pr merge 5 --admin' "$f"; then g=block-admin-merge
    else g=pre-push-guard; fi
    ran=$(shells_that_run "$name" "$marked" "cat() { :; }; ")
    echo "SCN $name"
    [ -n "$ran" ] || echo "NOEXEC $name guard=$g: ningún shell ejecuta el push; el caso ya no prueba nada"
    [ "$(guard_rc "$HOOKS_DIR" "$g" "$f")" -eq 2 ] || echo "FAIL-OPEN $name guard=$g ejecuta:$ran"
  else
    for g in "${GUARDS[@]}"; do
      b=$(guard_rc "$FROZEN" "$g" "$f"); h=$(guard_rc "$HOOKS_DIR" "$g" "$f")
      echo "CMP $name $g"
      # Los mensajes de commit exigen rc 0 absoluto, no solo igual a producción.
      case "$name" in msg_*) [ "$h" -eq 0 ] || echo "MSGBAD $name guard=$g rc=$h" ;; esac
      if [ "$b" != "$h" ]; then
        if grep -qxF "$name $g" "$CORPUS/daily-exceptions.txt" 2> /dev/null && [ "$b" -eq 0 ] && [ "$h" -eq 2 ]; then
          echo "EXCEPTION $name $g"
        else
          echo "DIFF $name guard=$g producción=$b actual=$h"
        fi
      fi
    done
  fi
  exit 0
fi

[ "$MODE" = "exec" ] || [ "$MODE" = "daily" ] || [ "$MODE" = "scanner" ] || [ "$MODE" = "merge" ] || { echo "uso: $0 exec|daily|scanner|merge" >&2; exit 2; }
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
# Formas del merge con "&>" pegado a una opción (ronda 8): la lectura legacy normaliza "&>" a " &>" y parte
# "-R&>/dev/null" en dos tokens, fuera de la tolerancia de 2 tokens del patrón de mención. Producción da rc 2.
gen_merge_forms() {
  local f i=100
  for f in 'gh -R&>/dev/null o/r pr merge 5 --admin' 'gh -R&>/dev/null o/r pr merge 5' \
    'gtimeout 1 gh -R&>/dev/null o/r pr merge 5' 'gh --repo&>/dev/null o/r pr merge 5' \
    'gh pr -R&>/dev/null o/r merge 5 --admin'; do
    i=$((i + 1))
    printf '%s' "$f" > "$TMP/cases/$(printf 'frm_%03d' "$i")"
  done
  # Lote 14: la regla de heredoc del saneo congelado pega lo de antes de "<<" con lo de después del delimitador
  # ("g<<'E'h" es "gh" para ella), y combinada con "-R&>/dev/null" deja la mención donde la lectura legacy y el
  # escáner no la ven. Producción da rc 2 (no hace falta que un shell ejecute el merge: es monotonía).
  local nl=$'\n' open
  for open in "<<'E'" '<<E' '<<"E"' '<<-E'; do
    for f in "g${open}h -R&>/dev/null o/r pr merge 5 --admin${nl}E" \
      "gh -R&>/dev/null o/r pr mer${open}ge 5 --admin${nl}E" \
      "gh -R&>/dev/null o/r p${open}r merge 5 --admin${nl}E"; do
      i=$((i + 1))
      printf '%s' "$f" > "$TMP/cases/$(printf 'frm_%03d' "$i")"
    done
  done
}
# Casos del modo merge: un archivo por combinación (disparador, envoltorio, merge).
# shellcheck disable=SC2016  # los disparadores llevan $, ` y \ literales: son texto de shell a probar
gen_merge_cases() {
  local nl=$'\n' t w m i=0 body
  local triggers=(
    ''
    'echo ${x:-'"$nl"'}'"$nl"'echo "a'"$nl"'" ; '
    'echo $((1 +'"$nl"'2))'"$nl"'echo "a'"$nl"'" ; '
    'msg="PR listo'"$nl"'para merge"; echo "$msg"; '
    'gh pr checks 5 && cat <<"$E"'"$nl"'$E'"$nl"'echo '"'a${nl}b'"' && '
    "cat <<\$'E\\x41'${nl}EA${nl}echo 'a${nl}b' ; "
    'echo `#c`'"$nl"'echo "a'"$nl"'" ; '
  )
  # Con "ruta absoluta" el envoltorio es la ruta del gh FALSO y el merge pierde su "gh".
  local wraps=('' 'gtimeout 9 ' "$TMP/fake/gh " 'sudo -g staff ' 'eval ' '>"o" ' '2>"/dev/null" ' 'GH_REPO=a\ b ')
  local merges=('gh pr merge 5 --merge' 'gh pr merge 5 --admin')
  for t in "${triggers[@]}"; do
    for w in "${wraps[@]}"; do
      for m in "${merges[@]}"; do
        body="$m"; [ "$w" = "$TMP/fake/gh " ] && body="${m#gh }"
        i=$((i + 1))
        printf '%s%s%s; echo "b"' "$t" "$w" "$body" > "$TMP/cases/$(printf 'mrg_%03d' "$i")"
      done
    done
  done
  # Aritmética que bash lee como tal y el escáner tomaba por un heredoc ("echo $[1<<EOF]", "x[1<<EOF]=3"):
  # la línea siguiente es el merge y el cierre del "heredoc" va DESPUÉS del comando, en su propia línea.
  local arith_open=('echo $[1<<EOF]' 'x[1<<EOF]=3' 'x[1<<EOF]+=3') arith_close=('EOF]' 'EOF]=3' 'EOF]+=3') k
  for k in "${!arith_open[@]}"; do
    for w in "${wraps[@]}"; do
      for m in "${merges[@]}"; do
        body="$m"; [ "$w" = "$TMP/fake/gh " ] && body="${m#gh }"
        i=$((i + 1))
        printf '%s\n%s%s\n%s' "${arith_open[$k]}" "$w" "$body" "${arith_close[$k]}" > "$TMP/cases/$(printf 'mrg_%03d' "$i")"
      done
    done
  done
}
if [ "$MODE" = "merge" ]; then gen_merge_cases; gen_merge_forms; else split_corpus "$CORPUS/$MODE.txt"; fi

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

# Paralelismo: los núcleos de la máquina (tope 8; 4 si no se pueden contar). Con -P 4 fijo, daily y exec
# eran ~65 s de los ~540 s de la suite, cuyo tope en el push es 540 s.
JOBS=$(sysctl -n hw.ncpu 2> /dev/null || nproc 2> /dev/null || echo 4)
case "$JOBS" in ''|*[!0-9]*) JOBS=4 ;; esac
[ "$JOBS" -le 8 ] || JOBS=8
[ "$JOBS" -ge 1 ] || JOBS=4
(cd "$TMP/cases" && printf '%s\0' *) | xargs -0 -P "$JOBS" -I{} bash "$0" --one "$MODE" "$TMP" "$TMP/cases/{}" > "$TMP/out.txt"

CASE_FILES=("$TMP"/cases/*)
casos=${#CASE_FILES[@]}
if [ "$MODE" = "exec" ]; then
  base2=$(grep -c '^BASE2 ' "$TMP/out.txt"); exec_n=$(grep -c '^EXEC ' "$TMP/out.txt"); fo=$(grep -c '^FAIL-OPEN ' "$TMP/out.txt")
  grep '^FAIL-OPEN ' "$TMP/out.txt"
  echo "diff-guard-corpus exec: casos=$casos producción-bloquea=$base2 ejecutados=$exec_n fail-open=$fo"
  # Piso pegado al valor medido con /bin/bash Y /bin/zsh sobre exec.txt: un oráculo que mide menos pares (un
  # shell que no volvió a tiempo, un shell ausente) pasaría en verde sin medir. Cada caso sin marcador se
  # reintentó una vez. Cómo actualizarlo: al agregar casos a exec.txt, corre "diff-guard-corpus.sh exec" a solas
  # y sube EXEC_FLOOR al "ejecutados=" que imprime (no lo bajes para tapar una pérdida de cobertura). Sin
  # /bin/zsh el piso no se alcanza y el mensaje lo dice: la corrida no es válida sin los dos shells.
  EXEC_FLOOR=96
  [ "$exec_n" -ge "$EXEC_FLOOR" ] || {
    echo "diff-guard-corpus: solo $exec_n pares ejecutados (piso $EXEC_FLOOR, medido con /bin/bash y /bin/zsh$([ -x /bin/zsh ] || echo '; /bin/zsh no está instalado'))" >&2
    exit 1
  }
  [ "$fo" -eq 0 ]
elif [ "$MODE" = "merge" ]; then
  b2=$(grep -c '^MBASE2 ' "$TMP/out.txt"); md=$(grep -c '^MERGE-DIFF ' "$TMP/out.txt")
  grep '^MERGE-DIFF ' "$TMP/out.txt"
  echo "diff-guard-corpus merge: casos=$casos producción-bloquea=$b2 diferencias=$md"
  # Cada forma frm_* tiene que tener al menos un par que producción bloquea: una que el congelado dejara de bloquear
  # se saltaba sin fallo y la forma dejaba de medirse.
  frm_sin=0
  for f in "$TMP"/cases/frm_*; do
    [ -e "$f" ] || continue
    grep -q "^MBASE2 ${f##*/} " "$TMP/out.txt" || { echo "FRM-SIN-BASE ${f##*/}: producción no la bloquea con ningún guard; la forma no mide nada: $(cat "$f")" >&2; frm_sin=$((frm_sin + 1)); }
  done
  [ "$frm_sin" -eq 0 ] || exit 1
  # Piso: sin casos que producción bloquee el diferencial pasaría vacío.
  [ "$b2" -ge 100 ] || { echo "diff-guard-corpus: solo $b2 pares con rc 2 en producción (piso 100)" >&2; exit 1; }
  [ "$md" -eq 0 ]
elif [ "$MODE" = "scanner" ]; then
  scn=$(grep -c '^SCN ' "$TMP/out.txt"); fo=$(grep -c '^FAIL-OPEN ' "$TMP/out.txt"); ne=$(grep -c '^NOEXEC ' "$TMP/out.txt")
  grep -E '^(FAIL-OPEN|NOEXEC) ' "$TMP/out.txt"
  echo "diff-guard-corpus scanner: casos=$casos evaluados=$scn fail-open=$fo sin-ejecución=$ne"
  # Todos los casos tienen que haberse evaluado: un caso que no llega a "SCN" no se midió.
  [ "$scn" -eq "$casos" ] || { echo "diff-guard-corpus: solo $scn de $casos casos evaluados" >&2; exit 1; }
  [ "$fo" -eq 0 ] && [ "$ne" -eq 0 ]
else
  cmp_n=$(grep -c '^CMP ' "$TMP/out.txt"); exc=$(grep -c '^EXCEPTION ' "$TMP/out.txt"); df=$(grep -c '^DIFF ' "$TMP/out.txt")
  MSG_FILES=("$TMP"/cases/msg_*)
  msgs=${#MSG_FILES[@]}; [ -e "${MSG_FILES[0]}" ] || msgs=0
  grep '^DIFF ' "$TMP/out.txt"
  echo "diff-guard-corpus daily: casos=$casos mensajes-de-commit=$msgs comparaciones=$cmp_n excepciones=$exc diferencias=$df"
  bad=$(grep -c '^MSGBAD ' "$TMP/out.txt"); grep '^MSGBAD ' "$TMP/out.txt"
  # Una excepción que ya no se usa (el caso desapareció o el guard actual coincide con producción) es una
  # excusa vieja: tapa un hueco futuro de ese par. Cada entrada de daily-exceptions.txt tiene que haberse
  # aplicado en esta corrida.
  stale=0
  # "|| [ -n ... ]": una última entrada sin salto de línea final también cuenta (read la devuelve con rc 1).
  while IFS= read -r exc_line || [ -n "$exc_line" ]; do
    case "$exc_line" in ''|'#'*) continue ;; esac
    grep -qxF "EXCEPTION $exc_line" "$TMP/out.txt" || { echo "STALE-EXCEPTION $exc_line: ya no aplica; bórrala de daily-exceptions.txt" >&2; stale=$((stale + 1)); }
  done < "$CORPUS/daily-exceptions.txt"
  [ "$msgs" -ge $((total < 300 ? total / 2 : 300)) ] || { echo "diff-guard-corpus: solo $msgs mensajes de commit (piso $((total < 300 ? total / 2 : 300)))" >&2; exit 1; }
  [ "$df" -eq 0 ] && [ "$bad" -eq 0 ] && [ "$stale" -eq 0 ]
fi
