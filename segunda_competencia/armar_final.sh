#!/usr/bin/env bash
# Entrega final: rankings promediados, epic 0,5 (5 corridas, 0,1 cada una) y
# bm 0,5 (4 corridas, 0,125 cada una), corte 11000. Espera la prod de bm_314159.
B=gs://drguidoneurocirugia_buckito2026/exp
D=/home/guido/dmeyf_eval/prod
OUT=/home/guido/dmeyf/exp/entrega_final
until gcloud storage ls $B/bm_314159/prediccion_202108.csv > /dev/null 2>&1; do sleep 60; done
mkdir -p $D/bm_314159
gcloud storage cp -q $B/bm_314159/prediccion_202108.csv $D/bm_314159/prediccion_202108.csv > /dev/null 2>&1
cd /home/guido/dmeyf
DMEYF_PROMEDIO=rank DMEYF_PESOS=5,5,5,5,4,4,4,4,4 DMEYF_SALIDA=$OUT Rscript segunda_competencia/ensamblar_primigenias.R \
  $D/bm_170383 $D/bm_423823 $D/bm_172877 $D/bm_314159 \
  $D/epic_170383 $D/epic_172877 $D/epic_314159 $D/epic_999983 $D/epic_423823
# la entrega es solo la lista de clientes, sin encabezado
tail -n +2 $OUT/entregas/K11000.csv > $OUT/gromadzyn.csv
Rscript -e '
suppressMessages(library(data.table))
d <- fread("datasets/competencia_02_crudo.csv.gz", select = c("numero_de_cliente", "foto_mes"))
c08 <- d[foto_mes == 202108, unique(numero_de_cliente)]
k <- fread(commandArgs(TRUE)[1], header = FALSE, col.names = "numero_de_cliente"); r <- fread(commandArgs(TRUE)[2], header = FALSE, col.names = "numero_de_cliente")
cat("CONTROL gromadzyn.csv:", nrow(k), "clientes | repetidos:", anyDuplicated(k$numero_de_cliente),
    "| fuera de 202108:", sum(!k$numero_de_cliente %in% c08),
    sprintf("| coincide con el respaldo: %.1f %%\n", 100 * mean(k$numero_de_cliente %in% r$numero_de_cliente)))
' $OUT/gromadzyn.csv /home/guido/dmeyf/exp/entrega_respaldo/gromadzyn.csv
echo "FINAL LISTO: $OUT/gromadzyn.csv"
