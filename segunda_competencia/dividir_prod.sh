#!/usr/bin/env bash
# Reparte la prod de bm_172877 entre vm12otrasemilla (parte 1/2) y vm12 (parte 2/2)
# en cuanto vm12 termina bm_423823. Corre en la maquina local:
#   nohup segunda_competencia/dividir_prod.sh > ~/dividir_prod.log 2>&1 &
#
# 1. vigila vm12 hasta que bm_423823 tiene prediccion_202108.csv
# 2. en vm12 arma un worktree de fc28dd2 (el commit que corre vm12otrasemilla) en
#    ~/dmeyf_fc28dd2, sin tocar ~/dmeyf (que tiene cambios sin commitear)
# 3. vm12 arranca la parte 2/2 (baja del bucket la cache y el wf de bm_172877)
# 4. vm12otrasemilla: espera a que termine el modelo en curso, corta y relanza como 1/2
# Cada VM queda con su vigia (logs ~/vigia_vm12.log y ~/vigia_vm12otrasemilla.log).

cd "$(dirname "$0")/.." || exit 1
ZONA=northamerica-northeast2-a
VIGIA=segunda_competencia/vigilar_vm.sh
log() { echo "$(date -u '+%F %T') UTC  $*"; }
en_vm() {  # en_vm <vm> <comando como drguidoneurocirugia>
  gcloud compute ssh "$1" --zone "$ZONA" --tunnel-through-iap --quiet \
    --command 'sudo -iu drguidoneurocirugia bash -s' 2>/dev/null <<< "$2"
}

log "1. espero a que vm12 termine bm_423823"
"$VIGIA" vm12 423823 || { log "el vigia de vm12 salio con error, freno"; exit 1; }

log "2. worktree de fc28dd2 en vm12"
for i in $(seq 1 10); do
  salida=$(en_vm vm12 'cd ~/dmeyf && git fetch -q origin && { [ -d ~/dmeyf_fc28dd2 ] || git worktree add -q --detach ~/dmeyf_fc28dd2 fc28dd2; } && git -C ~/dmeyf_fc28dd2 log --oneline -1')
  case "$salida" in fc28dd2*) log "worktree listo: $salida"; break ;; esac
  log "intento $i fallo ($salida), reintento en 1 min"; sleep 60
done
case "$salida" in fc28dd2*) ;; *) log "no pude armar el worktree, freno"; exit 1 ;; esac

log "3. vm12 arranca la parte 2/2"
SCRIPT=/home/drguidoneurocirugia/dmeyf_fc28dd2/segunda_competencia/baseline_mejorado.R \
ENV_EXTRA="DMEYF_PARTE=2/2" LOG_BASE=bm_172877_p2de2 \
  setsid nohup "$VIGIA" vm12 172877 >> ~/vigia_vm12.log 2>&1 < /dev/null &

log "4. vm12otrasemilla: espero el fin del modelo en curso (hasta 30 min)"
BITACORA=exp/bm_172877/bitacora_todo.txt
antes=$(en_vm vm12otrasemilla "grep -c 'lista en' ~/dmeyf/$BITACORA")
for i in $(seq 1 30); do
  sleep 60
  ahora=$(en_vm vm12otrasemilla "grep -c 'lista en' ~/dmeyf/$BITACORA")
  [[ "$antes" =~ ^[0-9]+$ && "$ahora" =~ ^[0-9]+$ && "$ahora" -gt "$antes" ]] && { log "modelo terminado ($antes -> $ahora)"; break; }
done
pkill -f "vigilar_vm.sh vm12otrasemilla"
en_vm vm12otrasemilla 'pkill -f baseline_mejorado.R; sleep 10; pgrep -f baseline_mejorado.R || echo cortado'
log "relanzo vm12otrasemilla como parte 1/2"
ENV_EXTRA="DMEYF_PARTE=1/2" LOG_BASE=bm_172877_p1de2 \
  setsid nohup "$VIGIA" vm12otrasemilla 172877 >> ~/vigia_vm12otrasemilla.log 2>&1 < /dev/null &
log "listo: los dos vigias siguen solos"
