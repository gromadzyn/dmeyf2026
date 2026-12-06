# Baseline mejorado: segunda competencia DMEyF 2026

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
| `ensamblar_primigenias.R` | Promedia las predicciones de varias primigenias |

## Etapas

Se elige con `DMEYF_ETAPA` (por defecto `todo`, las cuatro seguidas). Cada una se puede
lanzar sola, en otra VM, y es **reanudable**: si se corta, se relanza igual y sigue.

| Etapa | Qué hace | Deja |
|---|---|---|
| `datos` | Clase ternaria → borra 3 variables → data quality → FE intrames → sortea `azar` y marca las filas → lags/deltas 1, 2 y 12 + media histórica e intervalo, solo de las filas marcadas → caché | `datos/dataset.fst`, `datos/clase_por_mes.txt`, `datos/verificacion_media_hist.txt` |
| `bo` | Bayesiana (12 + 6 = 18 evaluaciones) en el fold 3 | `BO_log.txt`, `BO_top.txt`, `BO_bordes.txt` |
| `wf` | Top 10 de la bayesiana × 3 folds, 1 semilla → elige 5 | `wf/`, `WF_log.txt`, `WF_reporte.txt`, `WF_elegidos.txt` |
| `prod` | 5 elegidos × 10 semillas = 50 modelos, predice 202108 | `pred/`, `prediccion_202108.csv`, `entregas/`, `importancia_top1_s*.txt` |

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

## Decisiones y evidencia (para el oral)

### Datos y features

| Decisión | Evidencia / motivo |
|---|---|
| Clase ternaria y data quality iguales a BF_nuevo | No cambiar la definición de la clase. Data quality: una variable con todos ceros y ningún NA en un mes es un dato faltante (ej. `ccajas_depositos` en 202105), no un cero |
| Borrar `internet`, `tmobile_app`, `cmobile_app_trx` | Cambian de medición en 202010. Experimento de ponderación temporal, grupo A: borrarlas sumó ~+13 M al baseline |
| FE intrames (21 variables) | Experimento FE intrames: +4,6 M, ganó en 6/6 primigenias. `ctrx_quarter_norm` fue la variable n.º 1 |
| Totales Visa+Master con NA ignorados | Un cliente sin Master tiene NA en `Master_*`: su total es lo de Visa. NA solo si las dos son NA. Ratios: NA si el denominador es 0 o NA |
| Lags y deltas 1, 2 y 12, por observación | 1 y 2 del baseline. 12: experimento FE histórico (E3), ganó en los 4 meses del walk-forward, +6,7 M de media |
| NA del lag 12 se dejan como NA | Imputarlos o sacar esas filas empeoró (E3). En el fold 3, de 201903 a 201912 el lag 12 es todo NA |
| Media histórica + intervalo de predicción (t de Student, 95 %) | Exp_24 de Germán Reintgen (FE histórico, grupo B). Misma fórmula que su `agregar_intervalo_prediccion`, en el mismo dataset que los lags |
| Media histórica con `frollsum` adaptativo, no con suma acumulada global | Vectorizado (sin `by = cliente`). Con la suma acumulada global menos la del inicio del cliente, en `mcuentas_saldo` la suma de `x²` llega a 6e18 y el desvío sale mal (más del 1 %) en 24.507 filas: medido. `frollsum(algo = "exact")` con ventana = posición dentro del cliente suma solo dentro del cliente. Verificado contra la función de Germán: diferencia 0 en las 170 variables (modo rápido) y en `mcuentas_saldo`, `mpasivos_margen` y `Visa_msaldototal` (dataset completo), y a mano en 3 clientes |
| No ponderar meses (`ponderar_meses: false`) | La ganancia de ponderar venía casi toda de neutralizar las 3 variables borradas |
| Undersampling antes de los lags | El dataset completo con ~1.700 columnas no entra cómodo en RAM. Los lags se calculan con toda la historia y se guardan solo las filas usadas: el resultado es el mismo que hacer los lags primero |
| `numero_de_cliente` y `foto_mes` quedan como variables | Como BF_nuevo (solo saca la clase) |

### Validación y bayesiana

| Decisión | Evidencia / motivo |
|---|---|
| Walk-forward de la cátedra: 24 meses, 1 de gap, 1 de test | Diapositiva "Validación / esquema de folds". La ventana fija iguala el tamaño del entrenamiento en la bayesiana y en producción: no hay que reescalar `min_sum_hessian_in_leaf` (el `hp_conversion` de wf-rare) |
| Sin holdout 70/30 (cambio respecto de BF_nuevo) | Se valida contra un mes entero posterior, como wf-rare: mide lo que pasa en producción (predecir un mes que no se vio) |
| Bayesiana en un solo fold, el 3 (test 202104) | Mismo mes que Denicolay ("se re pudrió") y wf-rare. Un fold y no 3 para no triplicar el costo |
| Métrica: ganancia máxima suavizada (media móvil de 1001 envíos) | wf-rare. El máximo crudo cae en un pico de ruido. Se mide la ganancia, no la AUC: es lo que se premia |
| `kmaldicion = 4` | Denicolay ("3 o 4"). Un punto que supera al mejor se re-entrena con 3 semillas más y se queda con el peor valor: la maldición del ganador |
| 12 + 6 = 18 evaluaciones, kriging + EI | mlr3mbo como BF_nuevo. 12 = diseño inicial (4 × 3 hiperparámetros). Se lanzó con 12 + 18 y se cortó en 18 (primigenia 170383): de la eval 8 a la 18 la mejor pasó de 581,47 a 581,76 M (+0,3 M), mientras que cambiar la semilla mueve ~10 M; las 12 restantes costaban ~10–12 h. Todas las de 4 semillas cayeron entre 570,7 y 581,8 M |
| `learning_rate = 0.05` | El "acotado" de Denicolay: misma AUC que 0,005 con ~1/3 de los árboles |
| `max_bin = 31`, `feature_fraction = 0.5`, `feature_fraction_bynode = 0.2`, `min_data_in_leaf = 0` | BF_nuevo |
| Rangos: `num_iterations` 128–3000, `num_leaves` 32–2048, `min_sum_hessian_in_leaf` 1e-4–10 en escala log | La bayesiana busca el exponente (−4 a 1): así explora igual 0,001 que 1 |
| Aviso de bordes (top 5 a menos del 5 % de un borde) | La cátedra recomienda ampliar el rango en ese caso. Se mide en la escala de búsqueda |
| Walk-forward del top 10 en 3 folds, se eligen los 5 de mejor promedio | La bayesiana elige mirando un mes. 202105 y 202106 no los vio: el chequeo ataca el "se re pudrió" con 30 entrenamientos extra. El reporte trae también el promedio de esos dos meses solos, porque el fold 3 es el mes que usó la bayesiana para elegir |
| Semillas: primos sorteados con la primigenia (`generate_primes` + `sample`) | BF_nuevo. Las 4 de la maldición son las 4 primeras de las 10 de producción (mismo sorteo). El walk-forward usa las `ksemillerio` primeras (en esta configuración, la primera) |

### Producción

| Decisión | Evidencia / motivo |
|---|---|
| 5 configuraciones × 10 semillas = 50 modelos | Denicolay ("se re pudrió") y Laura: el top 1 de la bayesiana no predice el futuro |
| Promedio de probabilidades | Laura: rindió más que promediar rankings |
| Un único undersampling; entre semillas cambia solo la semilla de LightGBM | Así la diferencia entre modelos es solo la semilla y la configuración |
| Entrena 201907–202106, gap 202107, predice 202108 | La misma ventana de 24 meses, corrida hasta el final |
| Corte por defecto 11.000 | La meseta de la primera competencia (que predijo el mismo 202108) estuvo en ~10.750–11.500 |
| Ensamblar primigenias (opcional) | +4 a +10 M en el experimento de selección de meses |

### Lo que no se hace

- No se cambia la fórmula de ganancia ni la definición de `clase_ternaria`.
- No se usan pesos para BAJA+1: el experimento colaborativo no mostró mejora.
- No se eligen hiperparámetros ni corte mirando 202108 (no tiene clase).
- No se excluyen meses del entrenamiento (problema "Meses de entrenamiento", diapositivas 198–256). Grupo 5B:
  sacar 202001–202101 (baja proporción de bajas) dio +2,5 M y ganó en 5 de 6 primigenias, pero
  no es significativo (Wilcoxon p = 0,156; Holm 0,219), y sin ASPO (202003–202012) dio +1,1 M, tampoco
  significativo; sacar los últimos meses empata (1–3) o pierde (4 o más). Midieron solo 202106 y
  ellos mismos dicen no saber si se extrapola a agosto. Grupo 5A: sacar 8 meses "rotos" ganó +11,9 M
  en 202106 pero perdió −8,9 M en 202104: el efecto se da vuelta según el mes. Además, en la ventana
  fija de 24 meses sacar 202001–202101 deja ~11 meses de entrenamiento.

### Para tener en cuenta en la defensa

- **El promedio del walk-forward no es del todo independiente**: 1/3 es 202104, el mes con que
  la bayesiana eligió el top 10. Por eso el reporte muestra también el promedio de 202105 y 202106.
- **Una semilla por fold es ruidosa**: entre configuraciones del top 10, la diferencia puede ser
  del orden del ruido de una semilla.
- **La maldición penaliza a los que ganan**: en el top de la bayesiana, los puntos que superaron
  al mejor guardan el peor de 4 semillas y el resto su único valor. El walk-forward los vuelve
  a medir a todos igual.
- **Reproducibilidad**: semillas fijas, `deterministic = TRUE` y `force_row_wise = TRUE`. En la
  prueba, la misma bayesiana con 1 y con 16 hilos dio los mismos valores. LightGBM no lo
  garantiza en general con otra cantidad de hilos.
