# Guards congelados de 2ae66a8 (release 4.2.1)

Copia de los cinco guards bloqueantes y sus libs tal como estaban en producción
(`git show 2ae66a8:hooks/<archivo>`). No se usan como hooks: son el punto de
comparación de `tests/adversarial/diff-guard-corpus.sh` y del fuzz
(`fuzz-guard-oracle.sh`), que exigen que el saneo nuevo no deje pasar nada que
esta versión bloqueaba y que un shell ejecuta. No se editan.
