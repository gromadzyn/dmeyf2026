# Notebooks (solo lectura)

Los scripts `.R` y `.py` de los experimentos colaborativos (`lightgbm_bo.R`, `log_a_checkpoint.R`,
`target_engineering/`) y de la segunda competencia (`segunda_competencia/`), convertidos a `.ipynb`
para leerlos en GitHub como notebook. Solo tienen el código (sin ejecutar, sin salidas): los
comentarios de cada bloque quedan como celdas de texto.

**Los que se corren son los scripts originales**; estos se generan a partir de ellos. Si cambia un
script, regenerar (desde la raíz del repo):

```bash
for f in lightgbm_bo.R log_a_checkpoint.R target_engineering/*.R target_engineering/*.py \
         segunda_competencia/*.R segunda_competencia/*.py; do
  case $f in *.R) fmt=R:light; meta='{"kernelspec":{"name":"ir","display_name":"R","language":"R"},"language_info":{"name":"R"}}';;
             *.py) fmt=py:light; meta='{"kernelspec":{"name":"python3","display_name":"Python 3","language":"python"},"language_info":{"name":"python"}}';; esac
  out=notebooks/${f%.*}.ipynb; mkdir -p "$(dirname "$out")"
  uvx jupytext -q --from $fmt --to ipynb --update-metadata "$meta" -o "$out" "$f"
done
```
