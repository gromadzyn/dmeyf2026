#!/usr/bin/env bash
# Vigia de una VM spot: si GCP la apaga la vuelve a prender, y si el script
# no esta corriendo lo relanza (baseline_mejorado.R se reanuda solo: saltea lo
# que ya esta en disco). Termina cuando aparece prediccion_202108.csv.
#
# Uso (desde la maquina local, con gcloud autenticado):
#   nohup segunda_competencia/vigilar_vm.sh vm12otrasemilla 172877 > ~/vigia_vm12otrasemilla.log 2>&1 &
# Variables opcionales: ZONA, INTERVALO (segundos), ENV_EXTRA (ej. "DMEYF_PARTE=1/2"),
# CARPETA (por defecto bm_<primigenia>), LOG_BASE (nombre de los logs, por
# defecto CARPETA), SCRIPT (por defecto segunda_competencia/baseline_mejorado.R,
# relativo a ~/dmeyf), TOTAL (modelos de prod, por defecto 50), USUARIO (el de
# la VM con ~/dmeyf, por defecto drguidoneurocirugia; en la imagen labo-image, ds),
# LANZAR (comando a relanzar, desde ~/dmeyf, en vez de baseline_mejorado.R),
# PATRON (lo que busca pgrep para saber si corre) y FIN (archivo que marca el fin).
# Con la prod repartida: cuando esta parte termina y faltan modelos de la otra,
# espera; cuando el bucket tiene los TOTAL, relanza una vez y esa corrida baja
# los de la otra VM y arma el ensamble.

VM=${1:?falta el nombre de la VM}
PRIM=${2:?falta la semilla primigenia}
ZONA=${ZONA:-northamerica-northeast2-a}
INTERVALO=${INTERVALO:-300}
ENV_EXTRA=${ENV_EXTRA:-}
CARPETA=${CARPETA:-bm_$PRIM}
LOG_BASE=${LOG_BASE:-$CARPETA}
SCRIPT=${SCRIPT:-segunda_competencia/baseline_mejorado.R}
TOTAL=${TOTAL:-50}
USUARIO=${USUARIO:-drguidoneurocirugia}
LANZAR=${LANZAR:-}
PATRON=${PATRON:-baseline_mejorado.R}
FIN=${FIN:-exp/$CARPETA/prediccion_202108.csv}

log() { echo "$(date -u '+%F %T') UTC  $*"; }

remoto() {
  gcloud compute ssh "$VM" --zone "$ZONA" --tunnel-through-iap --quiet \
    --command "sudo -iu $USUARIO bash -s" 2>/dev/null <<EOF
cd ~/dmeyf || exit 1
if [ -f $FIN ]; then echo ESTADO=TERMINADO; exit 0; fi
if pgrep -f "$PATRON" > /dev/null; then
  echo "ESTADO=CORRIENDO \$(ls exp/$CARPETA/pred 2>/dev/null | wc -l) pred"
  exit 0
fi
ultimo=\$(ls -t exp/${LOG_BASE}*.log 2>/dev/null | head -1)
if [ -n "\$ultimo" ] && grep -q "prod: faltan" "\$ultimo"; then
  en_bucket=\$(gcloud storage ls gs://\$(cat bucket.txt)/exp/$CARPETA/pred/ 2>/dev/null | grep -c "\.rds\$")
  if [ "\$en_bucket" -lt $TOTAL ]; then echo "ESTADO=PARTE TERMINADA, espero a la otra (\$en_bucket de $TOTAL en el bucket)"; exit 0; fi
fi
n=2; while [ -e exp/${LOG_BASE}_r\$n.log ]; do n=\$((n+1)); done
if [ -n "$LANZAR" ]; then
  nohup $LANZAR > exp/${LOG_BASE}_r\$n.log 2>&1 < /dev/null &
else
  $ENV_EXTRA DMEYF_PRIMIGENIA=$PRIM DMEYF_ETAPA=todo nohup Rscript $SCRIPT \
    > exp/${LOG_BASE}_r\$n.log 2>&1 < /dev/null &
fi
disown
echo "ESTADO=RELANZADO log exp/${LOG_BASE}_r\$n.log"
EOF
}

log "vigilando $VM (primigenia $PRIM, cada ${INTERVALO}s)"
while true; do
  st=$(gcloud compute instances describe "$VM" --zone "$ZONA" --format='value(status)' 2>/dev/null)
  case "$st" in
    TERMINATED|STOPPED)
      log "$VM esta $st: la prendo"
      gcloud compute instances start "$VM" --zone "$ZONA" --quiet > /dev/null 2>&1 \
        || log "no pude prenderla (sin capacidad spot?), reintento en el proximo ciclo"
      sleep 60; continue ;;
    RUNNING)
      out=$(remoto)
      case "$out" in
        *ESTADO=TERMINADO*) log "termino: esta $FIN"; exit 0 ;;
        *ESTADO=*) log "${out#*ESTADO=}" ;;
        *) log "sin respuesta por SSH (puede estar booteando)" ;;
      esac ;;
    *) log "estado $st, espero" ;;
  esac
  sleep "$INTERVALO"
done
