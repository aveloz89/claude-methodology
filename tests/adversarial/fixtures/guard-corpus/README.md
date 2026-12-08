# Corpus de los guards

- `exec.txt`: casos de revisión (formato: línea `%%`, nombre, cuerpo; GPM, FPU, HRS y MAD son push a main,
  force push, reset --hard y merge --admin). `diff-guard-corpus.sh exec` exige que lo que producción
  (2ae66a8, copia en `../frozen-2ae66a8`) bloqueaba y un shell ejecuta siga bloqueando.
- `daily.txt`: comandos cotidianos. `diff-guard-corpus.sh daily` exige el mismo rc que producción.
- `daily-exceptions.txt`: pares "caso guard" donde producción daba rc 2 por un falso positivo: `pre-merge-check`
  de 2ae66a8 casaba "gh pr merge" sin ancla, así que un comentario (`ls | wc -l # gh pr merge later`) bloqueaba;
  el guard actual ancla el match a posición de comando (el guard corre ahora en cada Bash, sin `if`).
