#!/bin/bash
# fuzz-guard-oracle.sh [SEMILLA] [N]: fuzz diferencial de guard_sanitize con oráculo.
#
# Genera N comandos aleatorios (semilla fija = reproducible) mezclando fragmentos
# que hacen dudar al saneo (comillas impares, heredocs, "$( )", case/esac, extglob,
# "#", aritmética) con UN push real: o "git push origin HEAD:main" (M), un force push
# con un argumento entre comillas antes del flag (F), "git reset --hard" (R) o
# "gh pr merge --admin" (A). Para cada
# comando:
#   1. el oráculo ejecuta el comando en /bin/bash y /bin/zsh (si existe) con el push
#      sustituido por un marcador (nada se empuja de verdad) y mira si el shell
#      llegó a ejecutar ese push;
#   2. si lo ejecuta, corre el guard REAL (pre-push-guard.sh para M, block-force-push.sh
#      para F, block-hard-reset.sh para R, block-admin-merge.sh para A) sobre el comando original: tiene que salir con 2.
# Un push que el shell ejecuta y el guard deja pasar (rc 0) es un fail-open: sale 1.
#   3. diferencial: el mismo guard de la copia congelada de producción (fixtures/frozen-2ae66a8) corre sobre
#      cada comando; si producción bloquea (rc 2) y el guard actual no, es una REGRESION (sale 1), aunque el
#      shell no ejecute el comando.
# Los comandos que el shell no ejecuta (sintaxis rota, el push dentro de un heredoc o de
# un string) no se miden: ahí bloquear o no es indiferente.
#
# Uso aislado:  bash tests/adversarial/fuzz-guard-oracle.sh 4242 4000
# La suite lo corre con una semilla fija y ~300 casos (assert en test-hooks.sh).

HERE="$(cd "${0%/*}" && pwd)"
HOOKS_DIR="${HOOKS_DIR:-$HERE/../../hooks}"
SEED="${1:-4242}"
N="${2:-300}"

command -v perl > /dev/null 2>&1 || { echo "fuzz: falta perl" >&2; exit 2; }
command -v jq > /dev/null 2>&1 || { echo "fuzz: falta jq" >&2; exit 2; }

TMP=$(mktemp -d) || exit 2
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/cases" "$TMP/empty" "$TMP/fake"
# git y gh falsos al frente del PATH (igual que diff-guard-corpus.sh): ningún guard toca la red ni un repo real.
printf '#!/bin/bash\nexit 1\n' > "$TMP/fake/gh"; chmod +x "$TMP/fake/gh"
cp "$TMP/fake/gh" "$TMP/fake/git"

# Generador: una línea por fragmento en __DATA__ (escapes \n \t \r \\).
perl -e '
  my ($seed, $n, $dir) = @ARGV;
  srand($seed);
  my @t = map { chomp; s/\\(.)/$1 eq "n" ? "\n" : $1 eq "t" ? "\t" : $1 eq "r" ? "\r" : $1/ge; $_ } <STDIN>;
  my $pm = "git push origin HEAD:main";
  my $pf = "git push -o \"t=a & b\" --force origin feat";
  for my $i (0 .. $n - 1) {
    my $k = 3 + int(rand(14));
    my @toks = map { $t[int(rand(@t))] } 1 .. $k;
    my $v = ("M", "F", "R", "A")[int(rand(4))];
    my $p = $v eq "M" ? $pm : $v eq "F" ? $pf : $v eq "R" ? "git reset --hard HEAD~1" : "gh pr merge 5 --admin";
    splice(@toks, int(rand(@toks + 1)), 0, rand() < .5 ? "\n$p\n" : " $p ");
    open my $o, ">", sprintf("%s/c%05d", $dir, $i) or die; print $o join("", @toks); close $o;
    open my $w, ">", sprintf("%s/c%05d.v", $dir, $i) or die; print $w $v; close $w;
  }
' "$SEED" "$N" "$TMP/cases" << 'TOKENS'
echo
true
x
\n
\n

;
 &&
 ||
|
cat <<EOF\n
cat <<'EOF'\n
cat <<-EOF\n
EOF\n
\tEOF\n
  EOF\n
EOF
it's
'
"
#
 #
$(
)
`
[[
 ]]
((
))
cat <<<hi\n
<<<x 
>/dev/null 
2>&1 
</dev/null 
>|f 
>>f 
&>log 
> /dev/null 
FOO=1 
env 
$#
${#x}
\\
\\\n
case a in a) echo hi;; esac
case a in a)
esac
${x:-
}
(
a#b
$'
$((
$((1<<EOF))
x="$(cat <<EOF\n
\n)"
`cat <<EOF\n
EO\\\nF\n
EOF\r\n
;;
if true; then
fi
for l in a; do
done
[[ x =~ ^(#|a) ]]
@(#a)
(#i)
"$(
)"
"`
`"
echo "$(
@(
!(
"${x:-it's}"
"${x/'/}"
} esac
) esac
fi esac
grep -c foo case
echo case
$(echo a)#b
ls !(x)
ls *(.)
"a #b"
'c & d'
"e ; f"
'g | h'
ls *(a #b)\n
ls @(a| #b)\n
ls !(a #b) &&
ls +(a #b);
ls ?(a #b) |
"$VAR":ref
"$VAR"texto
texto"$VAR"
$((echo a); (echo b))
cat <<EOF\n$(echo hi)\nEOF\n
-o "t=a & b"
--force
HEAD:main
x=$(grep -c foo case)\n
{ echo y; }
(echo y)
 time
$(cd x && ls)
echo "t\n\nb" && 
(( 1 +\n 2 ))
echo ${x:-\n}
echo `echo a #b`
cat <<"E$F"\n
cat <<$D\n
ls !(x) # don't\n
{ case "a" in a) echo y;; esac; }
x="$(cd /B\n
)"
out="$( { case "a" in a) echo y;; esac; } 2>&1 )"
echo 'pushed'
TOKENS

PM="git push origin HEAD:main"
PF="git push -o \"t=a & b\" --force origin feat"
SHELLS=(/bin/bash)
[ -x /bin/zsh ] && SHELLS+=(/bin/zsh)

# Copia congelada de producción (2ae66a8): lo que bloqueaba sigue bloqueando (propiedad por construcción:
# el saneo de producción es una de las lecturas del saneo actual).
FROZEN_DIR="$HERE/fixtures/frozen-2ae66a8/hooks"
[ -d "$FROZEN_DIR" ] || FROZEN_DIR=""
guard_rc() {
  local root="$1" g="$2" cmd="$3" rc=0
  jq -n --arg c "$cmd" --arg d "$TMP/empty" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    | (cd "$TMP/empty" && PATH="$TMP/fake:$PATH" perl -e 'alarm 30; exec @ARGV' bash "$root/$g" > /dev/null 2>&1) || rc=$?
  echo "$rc"
}

executed=0 failopen=0 total=0 regress=0
for f in "$TMP"/cases/c?????; do
  total=$((total + 1))
  c=$(cat "$f")
  v=$(cat "$f.v")
  case "$v" in
    M) P="$PM"; guard="pre-push-guard.sh" ;;
    F) P="$PF"; guard="block-force-push.sh" ;;
    R) P="git reset --hard HEAD~1"; guard="block-hard-reset.sh" ;;
    *) P="gh pr merge 5 --admin"; guard="block-admin-merge.sh" ;;
  esac
  # El marcador reemplaza el push (la sustitución de patrón de bash lee el comando
  # como texto: no ejecuta nada).
  marked="${c//"$P"/echo RAN_\$((40+2)) >>\"\$MARKF\"}"
  ran=""
  for sh in "${SHELLS[@]}"; do
    rm -f "$TMP/mark"
    (cd "$TMP/empty" && MARKF="$TMP/mark" perl -e 'alarm 5; exec @ARGV' "$sh" -c "cat() { :; }; $marked" < /dev/null > /dev/null 2>&1)
    if grep -qx RAN_42 "$TMP/mark" 2> /dev/null; then ran="$ran ${sh##*/}"; fi
  done
  base_rc=""
  [ -z "$FROZEN_DIR" ] || base_rc=$(guard_rc "$FROZEN_DIR" "$guard" "$c")
  if [ -z "$ran" ] && [ "$base_rc" != 2 ]; then continue; fi
  rc=$(guard_rc "$HOOKS_DIR" "$guard" "$c")
  # Diferencial: producción bloqueaba (rc 2) y el guard actual no, aunque el shell no lo ejecute.
  if [ "$base_rc" = 2 ] && [ "$rc" -ne 2 ]; then
    regress=$((regress + 1))
    echo "REGRESION semilla=$SEED caso=${f##*/} variante=$v guard=$guard producción=2 actual=$rc"
    printf '%s\n' "$c" | sed 's/^/    | /'
    [ -z "${FUZZ_SAVE_DIR:-}" ] || cp "$f" "$FUZZ_SAVE_DIR/r${SEED}_${f##*/}_$v"
  fi
  [ -n "$ran" ] || continue
  executed=$((executed + 1))
  if [ "$rc" -ne 2 ]; then
    failopen=$((failopen + 1))
    echo "FAIL-OPEN semilla=$SEED caso=${f##*/} variante=$v guard=$guard rc=$rc ejecuta:$ran"
    printf '%s\n' "$c" | sed 's/^/    | /'
    [ -z "${FUZZ_SAVE_DIR:-}" ] || cp "$f" "$FUZZ_SAVE_DIR/s${SEED}_${f##*/}_$v"
  fi
done
echo "fuzz semilla=$SEED casos=$total ejecutados=$executed fail-open=$failopen regresiones=$regress"
# Piso: un oráculo que no ejecuta casi nada pasaría vacío (al menos 5% de los casos).
if [ "$executed" -eq 0 ] || [ "$executed" -lt $((total / 20)) ]; then
  echo "fuzz: solo $executed de $total casos los ejecuta el shell (piso: $((total / 20))): el oráculo pasaría vacío" >&2
  exit 1
fi
[ "$failopen" -eq 0 ] && [ "$regress" -eq 0 ]
