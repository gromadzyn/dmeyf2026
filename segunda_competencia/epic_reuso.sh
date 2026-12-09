#!/usr/bin/env bash
# Otra primigenia de epic reusando los hiperparametros que eligio epic_170383
# (sin bayesiana ni walk-forward propios): semillerio de primigenias.
#
# Uso, en la VM, desde ~/dmeyf:
#   nohup bash segunda_competencia/epic_reuso.sh <primigenia> > exp/epic_<primigenia>_reuso.log 2>&1 &
#
# Pasos (reanudable: saltea lo que ya esta):
#  1. si existe exp/bm_<primigenia>/datos, lo reusa con enlaces duros: epic y bm
#     tienen el mismo FE, asi que la cache es la misma (la huella lo verifica)
#  2. si no, DMEYF_ETAPA=datos
#  3. copia WF_elegidos.txt de epic_170383 (del bucket) y deja constancia
#  4. DMEYF_ETAPA=prod: 128 semillas nuevas (sorteadas con esta primigenia)
#  5. DMEYF_ETAPA=wfpred: predicciones de los folds para evaluar ensambles
# Al terminar deja exp/epic_<primigenia>/REUSO_FIN.

P=${1:?falta la primigenia}
ORIGEN=${ORIGEN:-epic_170383}
S=$(cd "$(dirname "$0")" && pwd)
cd ~/dmeyf || exit 1
E=exp/epic_$P
export DMEYF_YAML=$S/baseline_epic.yaml DMEYF_PRIMIGENIA=$P
correr() { DMEYF_ETAPA=$1 Rscript "$S/baseline_mejorado.R" || exit 1; }

mkdir -p "$E/datos"
if [ ! -f "$E/datos/dataset.fst" ] && [ -f "exp/bm_$P/datos/dataset.fst" ]; then
  cp -al "exp/bm_$P/datos/." "$E/datos/" 2>/dev/null || cp -a "exp/bm_$P/datos/." "$E/datos/"
  echo "datos reusados de exp/bm_$P"
fi
[ -f "$E/datos/dataset.fst" ] || correr datos

if [ ! -f "$E/WF_elegidos.txt" ]; then
  gcloud storage cp "gs://$(cat bucket.txt)/exp/$ORIGEN/WF_elegidos.txt" "$E/WF_elegidos.txt" || exit 1
  echo "Hiperparametros de $ORIGEN (WF_elegidos.txt copiado), sin bayesiana ni wf propios" > "$E/origen_hiperparametros.txt"
fi

[ -f "$E/prediccion_202108.csv" ] || correr prod
[ -f "$E/wfpred/wfpred_fold3_top1.rds" ] || DMEYF_WFPRED_TOP=1 correr wfpred
touch "$E/REUSO_FIN"
echo "REUSO_FIN epic_$P"
