# Corpus de los guards

- `exec.txt`: casos de revisión (formato: línea `%%`, nombre, cuerpo; GPM, FPU, HRS y MAD son push a main,
  force push, reset --hard y merge --admin). `diff-guard-corpus.sh exec` exige que lo que producción
  (2ae66a8, copia en `../frozen-2ae66a8`) bloqueaba y un shell ejecuta siga bloqueando.
- `daily.txt`: comandos cotidianos. `diff-guard-corpus.sh daily` exige el mismo rc que producción.
- `daily-exceptions.txt`: pares "caso guard" donde producción daba rc 2 por un falso positivo: `pre-merge-check`
  de 2ae66a8 casaba "gh pr merge" sin ancla, así que un comentario (`ls | wc -l # gh pr merge later`) bloqueaba;
  sin modo duda el guard actual solo mira la lectura principal del saneo (sin comentarios ni strings; el guard corre ahora en cada Bash, sin `if`); con modo duda mira todas las lecturas (como producción) para no perder monotonía, y ahí el comentario vuelve a bloquear.
- `diff-guard-corpus.sh merge`: no usa corpus; genera el producto disparadores del modo duda x envoltorios x `gh pr merge --merge|--admin` y exige que lo que producción bloquea en `pre-merge-check` o `block-admin-merge` siga bloqueando.
- `scanner.txt`: casos que el escáner de contexto léxico bloquea y la lectura de producción no (hallados por
  `fuzz-guard-oracle.sh` con las semillas 7, 11, 13, 14, 101, 202 y 303 sobre una copia de los hooks con el escáner
  reemplazado por el saneo legacy). `diff-guard-corpus.sh scanner` exige que un shell ejecute el push y que
  el guard salga con 2; sin el escáner nuevo falla.
