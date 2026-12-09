Baseline mejorado: segunda competencia DMEyF 2026

Predice las BAJA+2 de **202108** con LightGBM. Entrega: miércoles 9-dic antes de las 23:59.
Ganancia: +1.072.500 por cada BAJA+2 enviado, −27.500 por cualquier otro.

Parte del Baseline Final de la cátedra (`BF_nuevo.ipynb` + `config_nuevo.yaml`, repo
`germandasr/DMEyF_Exp_Colaborativos`). De `wf-rare/wf-rare.ipynb` toma `Estimar_lightgbm`
con `kmaldicion` y la ganancia suavizada.

| Archivo | Qué es |
|---|---|
| `baseline_mejorado.R` | El script: etapas `datos`, `bo`, `wf`, `prod` |
| `baseline_mejorado.yaml` | Toda la configuración (meses, FE, bayesiana, LightGBM) |
| `baseline_epic.yaml` | Variante con los hiperparámetros y el semillerío de `wf-epic` (árboles 32 × 32, lr 0,1–1,5, 32 semillas dentro de la BO, maldición 3, 128 semillas en producción) sobre este mismo pipeline. Se usa con `DMEYF_YAML=segunda_competencia/baseline_epic.yaml` y va a `exp/epic_<primigenia>` |
| `entregas.R` | Arma los archivos de entrega (lo usan los dos scripts) |
| `baseline_epicbase.yaml` | Variante epic **sin** el FE agregado (sin intrames, lag 12, media histórica, intervalo ni borrado de las 3 variables; quedan data quality y lags/deltas 1 y 2). Misma primigenia = mismo undersampling que `epic_<primigenia>`: aísla el efecto del FE. Va a `exp/epicbase_<primigenia>` |
| `ensamblar_primigenias.R` | Promedia las predicciones de varias corridas. `DMEYF_PROMEDIO=rank` promedia rankings (percentiles) y `DMEYF_PESOS` da un peso por corrida |
| `evaluar_pesos.R` | Grilla de pesos por familia (bm, epic, epicbase): ganancia por mes cortando en 9.000–13.000 envíos y suavizada, con promedio y peor mes de 202105–202106 |
| `reuso.sh` (y su primera versión `epic_reuso.sh`) | Otra primigenia de epic o bm **reusando los hiperparámetros** que eligió otra corrida (`WF_elegidos.txt`), sin bayesiana ni wf propios: semillerío de primigenias. Reusa la caché de datos de la otra familia (bm y epic tienen el mismo FE), admite `DMEYF_PARTE` y al final corre `wfpred` |
| `evaluar_ensambles.R` | Ganancia por mes (202106, 202105, 202104) de cada corrida y de sus ensambles, con las predicciones que deja la etapa `wfpred` |
| `vigilar_vm.sh` | Vigía local de una VM spot: la prende si GCP la apaga y relanza el script si no corre. Con la prod repartida espera los modelos de la otra parte y relanza una vez para el ensamble |
| `dividir_prod.sh` | Lo que se usó para repartir la prod de `bm_172877` entre dos VMs (`DMEYF_PARTE`) cuando se liberó una |
| `estabilidad_pred.R`, `informe_corrida.py`, `informe_comparacion.py` | Informes de una corrida y comparación bm vs epic (PDFs en esta carpeta) |

## Etapas

Se elige con `DMEYF_ETAPA` (por defecto `todo`, las cuatro seguidas). Cada una se puede
lanzar sola, en otra VM, y es **reanudable**: si se corta, se relanza igual y sigue.

| Etapa | Qué hace | Deja |
|---|---|---|
| `datos` | Clase ternaria → borra 3 variables → data quality → FE intrames → sortea `azar` y marca las filas → lags/deltas 1, 2 y 12 + media histórica e intervalo, solo de las filas marcadas → caché | `datos/dataset.fst`, `datos/clase_por_mes.txt`, `datos/verificacion_media_hist.txt` |
| `bo` | Bayesiana (12 + 6 = 18 evaluaciones) en el fold 3 | `BO_log.txt`, `BO_top.txt`, `BO_bordes.txt` |
| `wf` | Top 10 de la bayesiana × 3 folds, 1 semilla → elige 5 | `wf/`, `WF_log.txt`, `WF_reporte.txt`, `WF_elegidos.txt` |
| `prod` | 5 elegidos × 10 semillas = 50 modelos, predice 202108 | `pred/`, `prediccion_202108.csv`, `entregas/`, `importancia_top1_s*.txt` |
| `wfpred` | (aparte, no entra en `todo`) reentrena los `DMEYF_WFPRED_TOP` (1) mejores del wf en los 3 folds con las mismas semillas y guarda las probabilidades. La ganancia se compara con `WF_log.txt`: reproduce exacto | `wfpred/wfpred_fold<k>_top<i>.rds` |

Particiones (las imprime el script y quedan en `particiones.txt`):

| Partición | Entrena (24 meses) | Gap | Test |
|---|---|---|---|
| fold 1 | 201905–202104 | 202105 | 202106 |
| fold 2 | 201904–202103 | 202104 | 202105 |
| fold 3 (bayesiana) | 201903–202102 | 202103 | 202104 |
| producción | 201907–202106 | 202107 | 202108 |

En entrenamiento: todas las BAJA+1 y BAJA+2, más el 10 % de los CONTINUA (`azar <= 0.10`,
el mismo `azar` en todas las particiones). El mes de test se usa entero. BAJA+1 y BAJA+2
son la clase positiva, sin pesos.

### Cómo se reanuda

- **bayesiana**: cada evaluación se escribe en `BO_log.txt` apenas termina (números con 17
  dígitos). Al relanzar, mlr3mbo vuelve a proponer los mismos puntos: la semilla se fija
  antes de optimizar y al final de cada evaluación, como la plantilla. Si el punto ya está
  en el log, se devuelve ese valor sin entrenar. Si el punto propuesto no coincide con el
  log, el script frena. Con 18 evaluaciones en el log, la bayesiana se saltea.
- **walk-forward y producción**: cada entrenamiento deja su archivo (`wf/wf_fold{k}_top{r}.txt`,
  `pred/pred_top{k}_s{semilla}.rds`), escrito a `.tmp` y renombrado. Lo que ya existe no se
  re-entrena.
- **configuración**: la primera vez se guarda `config_usada.yaml`. Si al relanzar la
  configuración cambió (salvo el corte de envíos y los hilos), el script frena en vez de
  mezclar resultados. La caché tiene su propia huella (`datos/huella.yaml`).

Probado en modo rápido: cortes con `kill -9` a mitad de la bayesiana (después de la primera
iteración con kriging) y a mitad de producción. El `BO_log.txt` reanudado es idéntico al de
una corrida sin cortes, y `prediccion_202108.csv` de una corrida cortada y repartida en 2
partes es idéntica byte a byte a la de una corrida de un tirón.

## Cómo correrlo en GCP

**VM sugerida**: 16 vCPU y 64 GB de RAM (por ejemplo `n2-standard-16`), disco de 50 GB.

Medido en una máquina de 16 CPUs y 61 GB, con el dataset completo:

| Etapa `datos` | Valor |
|---|---|
| Tiempo | 3,2 min |
| Pico de memoria (RSS) | 24 GB |
| Filas guardadas | 1.049.098 de 4.707.495 |
| Columnas | 1.704 (1.702 para entrenar: todo menos `clase_ternaria` y `azar`) |
| Caché `datos/dataset.fst` | 5,0 GB |
| Clase de 202106 | 1.098 BAJA+2, 874 BAJA+1, 162.142 CONTINUA |

Las otras etapas cargan la caché (~14 GB en memoria), arman la matriz del fold y la
liberan. Calculado, no medido: con 64 GB sobra. El tiempo de cada entrenamiento con el
dataset completo **no está medido**. Conviene mirar los minutos de las primeras
evaluaciones de `BO_log.txt` antes de decidir cuántas VMs usar en `wf` y `prod`.

La etapa `datos` no depende de los hilos. `bo` es secuencial (cada evaluación depende de
las anteriores): conviene la VM con más CPUs. `wf` y `prod` se reparten entre VMs.

```bash
cd ~/dmeyf && git pull
mkdir -p ~/dmeyf/exp                         # en un clone nuevo no existe y el > del log fallaria
echo mi-bucket > ~/dmeyf/bucket.txt          # opcional: respaldo en gs://mi-bucket/exp/bm_170383/

# 1. datos (una vez por primigenia)
DMEYF_ETAPA=datos nohup Rscript segunda_competencia/baseline_mejorado.R > ~/dmeyf/exp/bm_datos.log 2>&1 &

# 2. bayesiana
DMEYF_ETAPA=bo nohup Rscript segunda_competencia/baseline_mejorado.R > ~/dmeyf/exp/bm_bo.log 2>&1 &

# 3. walk-forward: en una VM, o repartido en 3 VMs (cada una con su parte)
DMEYF_ETAPA=wf DMEYF_PARTE=1/3 nohup Rscript segunda_competencia/baseline_mejorado.R > ~/dmeyf/exp/bm_wf1.log 2>&1 &
#    la última parte en terminar arma WF_log.txt y WF_elegidos.txt; si no estaba
#    el bucket, juntar las carpetas wf/ y relanzar DMEYF_ETAPA=wf en una sola VM

# 4. producción: igual, por ejemplo DMEYF_PARTE=1/5 ... 5/5
DMEYF_ETAPA=prod DMEYF_PARTE=1/5 nohup Rscript segunda_competencia/baseline_mejorado.R > ~/dmeyf/exp/bm_prod1.log 2>&1 &

# entrega con otro corte, sin re-entrenar nada
DMEYF_ETAPA=prod DMEYF_ENVIOS=10500 Rscript segunda_competencia/baseline_mejorado.R
```

Con bucket, cada VM baja al empezar lo que le falta (`--no-clobber`): una VM nueva que hace
`wf` baja la caché y el `BO_log.txt`. Los checkpoints se suben apenas terminan. Cada VM sube
con `cp` solo sus archivos (su bitácora, el log que escribe), así no pisa los de otra.

**Seguimiento**: `bitacora_<etapa>[_p<i>de<n>].txt` tiene fecha, memoria libre (`MemAvailable`)
y cada paso. `commit_<etapa>.txt` tiene el commit con que se lanzó cada etapa.

**Variables de entorno**: `DMEYF_HOME` (`~/dmeyf`), `DMEYF_HILOS` (todos los CPUs),
`DMEYF_PRIMIGENIA` (170383), `DMEYF_PARTE` (`1/1`), `DMEYF_ENVIOS` (11000),
`DMEYF_RAPIDO` (`1` = prueba), `DMEYF_YAML`, `DMEYF_EXP` (nombre de la carpeta).

### Otras primigenias

```bash
DMEYF_PRIMIGENIA=<otra> DMEYF_ETAPA=todo nohup Rscript segunda_competencia/baseline_mejorado.R > ~/dmeyf/exp/bm_<otra>.log 2>&1 &
# cuando terminen:
Rscript segunda_competencia/ensamblar_primigenias.R exp/bm_170383 exp/bm_<otra> [exp/bm_<otra2>]
```

Cada primigenia tiene su carpeta y su propia caché (el undersampling depende de la semilla).

**Ensamblar bm con epic: promediar rankings, no probabilidades.** Las escalas son muy
distintas: en el puesto 11.000, bm da 0,0008 y epic 0,26 (bm tiene casi todo pegado a 0 y a 1).
Promediando probabilidades, el top 11.000 de bm_170383 + epic_170383 coincide 99,4 % con epic
solo: bm no pesa. Promediando rankings coincide 94 % con cada uno. Dentro de una misma familia
(semillas o primigenias de bm) se sigue promediando probabilidades. Dato: dos primigenias de bm
coinciden 89,5 % en el top 11.000, casi lo mismo que bm vs epic (88,3 %).

**Resultados (predicciones de los folds, etapa `wfpred`)**: ensamblar bm y epic por rankings
gana ~8 M sobre la mejor familia sola y 15–24 M sobre cada corrida sola, en 202105–202106 y
cortando en 11.000. La meseta va de 0,4 a 0,6 de peso para epic. `epicbase` (epic sin el FE
agregado) rinde 15–23 M menos que epic en esos meses y la grilla le da peso 0: **el FE
agregado ayuda**.

```bash
DMEYF_PROMEDIO=rank DMEYF_PESOS=1,1,1,1 Rscript segunda_competencia/ensamblar_primigenias.R \
  exp/bm_170383 exp/bm_423823 exp/bm_172877 exp/epic_170383
```

### Modo rápido

`DMEYF_RAPIDO=1` corre todo con 5.000 clientes al azar (con toda su historia), los mismos
meses y folds, árboles chicos, 4+2 evaluaciones (el kriging necesita más puntos que
hiperparámetros), 2 configuraciones y 2 semillas. Va a `exp/bm_170383_rapido/` y tarda unos
minutos. En modo rápido la media histórica se verifica contra la función de Germán en
**todas** las variables. En la corrida real se verifica en 3.

## Salidas

- `WF_reporte.txt`: los 10 chequeados, con la ganancia y los envíos óptimos en 202104, 202105
  y 202106, el promedio, el promedio de los dos meses que la bayesiana no vio, y la marca de
  los 5 elegidos. Referencia del baseline: ~490–495 M en 202106 y ~565 M en 202104.
- **Estimación del desempeño**: la ganancia promedio de los 5 elegidos en los 3 folds (en la
  bitácora de `wf` y de `prod`). No hay modo test aparte: 202106 ya es el fold 1.
- `prediccion_202108.csv`: `numero_de_cliente, prob, posicion`.
- `entregas/K<N>.csv` (N = 10.000 a 12.000 de a 500): los `numero_de_cliente` de los primeros N.
- `entregas/entrega_<envios>_Predicted.csv`: `numero_de_cliente, Predicted` (0/1) al corte
  elegido (11.000 por defecto). El formato no está confirmado: se generan los dos.
- `baseline_mejorado.yaml` (copia), `config_usada.yaml`, `commit_*.txt`.

## Entrega final (2026-12-09)

`armar_final.sh`: promedio de rankings de 9 corridas, epic 0,5 (epic_170383, 172877, 314159, 999983, 423823) y
bm 0,5 (bm_170383, 423823, 172877, 314159), corte 11000 envios. Las corridas que no son 170383 reusan los
hiperparametros del walk-forward de la 170383 de su familia. Pesos elegidos con `evaluar_pesos.R` sobre 202106
y 202105: la meseta 0,4-0,6 de epic da 410-412 M (ruido +-3 M), contra 409 solo bm y 398 solo epic; 0,5 es el centro.
