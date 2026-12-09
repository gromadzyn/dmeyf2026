#!/usr/bin/env bash
# Otra primigenia de una familia (epic o bm) reusando los hiperparametros que
# eligio otra corrida (sin bayesiana ni walk-forward propios): semillerio de
# primigenias. Generaliza epic_reuso.sh y admite prod repartida (DMEYF_PARTE).
#
# Uso, en la VM, desde ~/dmeyf:
#   FAMILIA=bm DMEYF_PARTE=2/3 nohup bash segunda_competencia/reuso.sh 314159 > exp/bm_314159_p2.log 2>&1 &
# Variables: FAMILIA (epic | bm, por defecto epic), ORIGEN (corrida de la que se
# toman los hiperparametros: epic_170383 | bm_170383), DMEYF_PARTE (1/1).
#
# Pasos (reanudable: saltea lo que ya esta):
#  1. cache de datos: la de exp/bm_<P> o exp/epic_<P> si esta en el disco (enlaces
#     duros; bm y epic tienen el mismo FE, la huella lo verifica), si no la del
#     bucket, y si no DMEYF_ETAPA=datos
#  2. WF_elegidos.txt de ORIGEN (del bucket), con constancia en origen_hiperparametros.txt
#  3. DMEYF_ETAPA=prod (semillas nuevas, sorteadas con esta primigenia). Si es una
#     parte y faltan modelos de otras, termina con "prod: faltan" y sin marca de fin:
#     el vigia relanza cuando el bucket tiene todos y esa vuelta arma el ensamble
#  4. solo la parte 1: DMEYF_ETAPA=wfpred (predicciones de los folds)
#  5. marca exp/<familia>_<P>/REUSO_FIN_<i>de<n>

P=${1:?falta la primigenia}
FAMILIA=${FAMILIA:-epic}
case $FAMILIA in
  epic) YAML=baseline_epic.yaml; ORIGEN=${ORIGEN:-epic_170383} ;;
  bm)   YAML=baseline_mejorado.yaml; ORIGEN=${ORIGEN:-bm_170383} ;;
  *) echo "FAMILIA tiene que ser epic o bm"; exit 1 ;;
esac
PARTE=${DMEYF_PARTE:-1/1}
S=$(cd "$(dirname "$0")" && pwd)
cd ~/dmeyf || exit 1
B=gs://$(cat bucket.txt)/exp
E=exp/${FAMILIA}_$P
export DMEYF_YAML=$S/$YAML DMEYF_PRIMIGENIA=$P DMEYF_PARTE=$PARTE
correr() { DMEYF_ETAPA=$1 Rscript "$S/baseline_mejorado.R" || exit 1; }

mkdir -p "$E/datos"
for otra in bm epic; do
  d=exp/${otra}_$P
  if [ ! -f "$E/datos/dataset.fst" ] && [ "$d" != "$E" ] && [ -f "$d/datos/dataset.fst" ]; then
    cp -al "$d/datos/." "$E/datos/" 2>/dev/null || cp -a "$d/datos/." "$E/datos/"
    echo "datos reusados de $d"
  fi
done
for otra in bm epic; do
  if [ ! -f "$E/datos/dataset.fst" ] && gcloud storage ls "$B/${otra}_$P/datos/dataset.fst" > /dev/null 2>&1; then
    gcloud storage rsync --recursive "$B/${otra}_$P/datos" "$E/datos" && echo "datos bajados de $B/${otra}_$P/datos"
  fi
done
[ -f "$E/datos/dataset.fst" ] || correr datos

if [ ! -f "$E/WF_elegidos.txt" ]; then
  gcloud storage cp "$B/$ORIGEN/WF_elegidos.txt" "$E/WF_elegidos.txt" || exit 1
  echo "Hiperparametros de $ORIGEN (WF_elegidos.txt copiado), sin bayesiana ni wf propios" > "$E/origen_hiperparametros.txt"
fi

[ -f "$E/prediccion_202108.csv" ] || correr prod
if [ ! -f "$E/prediccion_202108.csv" ]; then
  echo "prod: faltan modelos de otras partes (esta parte $PARTE termino)"
  exit 0
fi
if [ "${PARTE%%/*}" = 1 ] && [ ! -f "$E/wfpred/wfpred_fold3_top1.rds" ]; then
  DMEYF_PARTE=1/1 DMEYF_WFPRED_TOP=1 correr wfpred
fi
touch "$E/REUSO_FIN_${PARTE/\//de}"
echo "REUSO_FIN ${FAMILIA}_$P parte $PARTE"
