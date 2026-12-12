# Corpus de los guards

- `exec.txt`: casos de revisión (formato: línea `%%`, nombre, cuerpo; GPM, FPU, HRS y MAD son push a main,
  force push, reset --hard y merge --admin). `diff-guard-corpus.sh exec` exige que lo que producción
  (2ae66a8, copia en `../frozen-2ae66a8`) bloqueaba y un shell ejecuta siga bloqueando.
- `daily.txt`: comandos cotidianos. `diff-guard-corpus.sh daily` exige el mismo rc que producción.
- `daily-exceptions.txt`: pares "caso guard" donde el guard actual da rc 2 y producción daba rc 0 (solo se admite esa
  dirección, la más estricta). Hoy `x06 block-admin-merge`: el comentario `# gh pr merge 5 --admin`. La mención de
  merge sin ancla mira siempre la lectura legacy (el saneo de producción) además de la principal, así que en
  `pre-merge-check` un comentario que menciona `gh pr merge` bloquea igual que en 2ae66a8 (ya no hay excepciones ahí:
  se perdió la mejora de comentarios para que la detección sea monótona frente a producción por construcción).
  `block-admin-merge` de 2ae66a8 estaba anclado y no bloqueaba ese comentario; el actual sí, de ahí la excepción.
  Una entrada que no se aplica en la corrida (`STALE-EXCEPTION`) hace fallar `daily`: bórrala.
- `diff-guard-corpus.sh merge`: no usa corpus; genera las formas con `&>` pegado a una opción (`gh -R&>/dev/null o/r pr merge 5 --admin`, ronda 8) y el producto disparadores del modo duda x envoltorios x `gh pr merge --merge|--admin` y exige que lo que producción bloquea en `pre-merge-check` o `block-admin-merge` siga bloqueando.
- `scanner.txt`: casos que el escáner de contexto léxico bloquea y la lectura de producción no (hallados por
  `fuzz-guard-oracle.sh` con las semillas 7, 11, 13, 14, 101, 202 y 303 sobre una copia de los hooks con el escáner
  reemplazado por el saneo legacy). `diff-guard-corpus.sh scanner` exige que un shell ejecute el push y que
  el guard salga con 2; sin el escáner nuevo falla.
  Los `scn-arith-*` y `scn-subscript-*` (`echo $[1<<EOF]`, `x[1<<EOF]=3`) son controles de monotonía: producción también
  los bloquea (la lectura legacy). El escáner NO interpreta `nombre[…]=` ni `$[ … ]` de forma especial: un `<<` ahí abre
  heredoc como en 417d006; lo que bash lee como aritmética lo cubren las otras lecturas (legacy en los cinco guards,
  frozen en los de gh), salvo cuando una línea posterior es igual al delimitador que ve el saneo (ver «Fuera de alcance»
  en `hooks/lib/guard-matching.sh`).
  Los `scn-subdoubt-*` (`echo { x[1<<EOF]=3`, `: || x[1<<EOF]=3`, `false && x[1<<EOF]=3`, función) los ejecuta `/bin/bash` (`{` como argumento) o `/bin/zsh` (`: ||`, `false &&`, función; abre heredoc aunque esté en posición de comando); el modo `scanner` da el caso por ejecutado si lo ejecuta cualquiera de los dos. Los de la forma `! x[1<<EOF]=3` / comando / `EOF]=3` (bash asigna y ejecuta la línea siguiente) quedaron fuera: producción y 417d006 tampoco los bloquean (ver «Fuera de alcance» en `hooks/lib/guard-matching.sh`).
  Los `scn-subhash-*` (`echo a[ #]=1 '` + línea siguiente, con `"`, `+=`, `a[;#]`, `a[1 #]` y `echo "$(echo a[)]=1" # it's`) son de la ronda 10: bash ejecuta la línea siguiente, porque en posición de argumento ` #` abre un comentario y `a[` queda como palabra suelta.
  Los `scn-backtick-odd-quote-*` (una comilla simple sin pareja dentro de backticks) sí son del escáner: producción los dejaba pasar y
  `/bin/bash` ejecuta el comando (`/bin/zsh` no).
  Los `scn-subprefix-*` (`echo >&x[1<<EOF]=3`, `echo {x[1<<EOF]=3`, `echo \;x[1<<EOF]=3`, `echo a=b{x[1<<EOF]=3` con un apóstrofe en el cuerpo) son del escáner: producción los dejaba pasar (rc 0), 417d006 y el escáner actual los bloquean, y `/bin/bash` ejecuta el comando.
  Los `scn-backtick-nested-odd-quote-*` (`` echo `echo ${x:-a'}` ; <cmd> ``) son del escáner: la comilla sin pareja anidada en un backtick; producción también los dejaba pasar.
