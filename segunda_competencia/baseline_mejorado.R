# Baseline mejorado - segunda competencia DMEyF 2026 (Guido Gromadzyn)
#
# Predice las BAJA+2 de 202108 con LightGBM. Parte del Baseline Final de la
# catedra (BF_nuevo.ipynb + config_nuevo.yaml, repo germandasr/DMEyF_Exp_Colaborativos)
# y toma de wf-rare/wf-rare.ipynb la maldicion del ganador (kmaldicion) y la
# ganancia suavizada. Todas las decisiones y su evidencia estan en README.md.
#
# Etapas (DMEYF_ETAPA), cada una se puede lanzar sola y en otra VM:
#   datos  clase ternaria, data quality, FE intrames, undersampling, lags y
#          media historica + intervalo de prediccion -> cache en datos/
#   bo     bayesiana (mlr3mbo) sobre el fold 3: entrena 201903-202102, test 202104
#   wf     chequeo walk-forward: top 10 de la bayesiana x 3 folds -> elige 5
#   prod   5 elegidos x 10 semillas, entrena 201907-202106, predice 202108
#   todo   las cuatro seguidas (por defecto)
#   wfpred (aparte, despues de wf) reentrena los DMEYF_WFPRED_TOP (1) mejores del
#          walk-forward en los 3 folds con las mismas semillas del wf y guarda
#          las probabilidades en wfpred/: sirve para medir ensambles por mes
# Todas son reanudables: si se cortan, se vuelven a lanzar igual.
#
# Variables de entorno:
#   DMEYF_HOME        carpeta base (por defecto ~/dmeyf)
#   DMEYF_HILOS       hilos de LightGBM (por defecto todos los CPUs)
#   DMEYF_PRIMIGENIA  semilla primigenia (por defecto la del yaml, 170383)
#   DMEYF_PARTE       i/n: reparte wf y prod entre n VMs (por defecto 1/1)
#   DMEYF_ENVIOS      corte de la entrega (por defecto el del yaml, 11000)
#   DMEYF_RAPIDO      1 = prueba de punta a punta con 5.000 clientes
#   DMEYF_YAML        otro archivo de configuracion
#   DMEYF_EXP         otro nombre para la carpeta del experimento
# Respaldo: si existe ~/dmeyf/bucket.txt con el nombre de un bucket, la
# carpeta del experimento se sube a gs://<bucket>/exp/<carpeta>/.
#
# Uso: DMEYF_ETAPA=bo nohup Rscript segunda_competencia/baseline_mejorado.R > ~/dmeyf/exp/bm_bo.log 2>&1 &

cat(format(Sys.time(), "%a %b %d %X %Y"), "\n")
rm(list = ls(all.names = TRUE))
invisible(gc(full = TRUE, verbose = FALSE))

# Librerias ---------------------------------------------------------------

# sin sudo no se puede escribir en la biblioteca del sistema: los paquetes
# que falten se instalan en la biblioteca personal (como lightgbm_bo.R)
lib_usuario <- path.expand(strsplit(Sys.getenv("R_LIBS_USER"), .Platform$path.sep)[[1]][1])
dir.create(lib_usuario, showWarnings = FALSE, recursive = TRUE)
.libPaths(c(lib_usuario, .libPaths()))

instalar_y_cargar <- function(paquetes) {
  for (p in paquetes) {
    if (!suppressWarnings(require(p, character.only = TRUE, quietly = TRUE))) {
      install.packages(p, lib = lib_usuario, repos = "https://cloud.r-project.org",
                       Ncpus = parallel::detectCores())
      library(p, character.only = TRUE)
    }
  }
}

instalar_y_cargar(c(
  "data.table", "R.utils", "yaml", "lightgbm", "primes", "fst",
  "mlr3", "mlr3mbo", "mlr3learners", "bbotk", "paradox", "DiceKriging"
))

# el generador de la plantilla de la catedra, fijo para todo el script
RNGkind("L'Ecuyer-CMRG")
options(scipen = 999, datatable.print.nrows = 50)

# Parametros --------------------------------------------------------------

args_r <- commandArgs(trailingOnly = FALSE)
archivo_script <- sub("^--file=", "", grep("^--file=", args_r, value = TRUE))
DIR_SCRIPT <- if (length(archivo_script) == 1) dirname(normalizePath(archivo_script)) else getwd()
source(file.path(DIR_SCRIPT, "entregas.R"))

ETAPA <- Sys.getenv("DMEYF_ETAPA", "todo")
if (!ETAPA %in% c("datos", "bo", "wf", "prod", "todo", "wfpred")) {
  stop("DMEYF_ETAPA tiene que ser datos, bo, wf, prod, todo o wfpred (no '", ETAPA, "')")
}
RAPIDO <- Sys.getenv("DMEYF_RAPIDO", "0") == "1"

ARCH_YAML <- Sys.getenv("DMEYF_YAML", file.path(DIR_SCRIPT, "baseline_mejorado.yaml"))
config <- read_yaml(ARCH_YAML)

# en modo rapido, la seccion rapido: pisa a la configuracion normal
if (RAPIDO) config <- modifyList(config, config$rapido)
config$rapido <- NULL

prim_env <- Sys.getenv("DMEYF_PRIMIGENIA", "")
if (prim_env != "") config$semilla_primigenia <- as.integer(prim_env)
PRIMIGENIA <- as.integer(config$semilla_primigenia)
if (is.na(PRIMIGENIA)) stop("DMEYF_PRIMIGENIA tiene que ser un entero")

ENVIOS <- as.integer(Sys.getenv("DMEYF_ENVIOS", config$produccion$envios))
if (is.na(ENVIOS) || ENVIOS < 1) stop("DMEYF_ENVIOS tiene que ser un entero >= 1")
CORTES <- with(config$produccion$cortes, seq(desde, hasta, by = paso))

# DMEYF_PARTE = "i/n": esta VM hace la parte i de n del walk-forward y de produccion
PARTE_TXT <- Sys.getenv("DMEYF_PARTE", "1/1")
PARTE <- as.integer(strsplit(PARTE_TXT, "/", fixed = TRUE)[[1]])
if (length(PARTE) != 2 || anyNA(PARTE) || PARTE[2] < 1 || PARTE[1] < 1 || PARTE[1] > PARTE[2]) {
  stop("DMEYF_PARTE tiene que ser i/n con 1 <= i <= n, ej. 2/3 (no '", PARTE_TXT, "')")
}
SUFIJO_PARTE <- if (PARTE[2] == 1) "" else paste0("_p", PARTE[1], "de", PARTE[2])

HILOS <- suppressWarnings(as.integer(Sys.getenv("DMEYF_HILOS", parallel::detectCores())))
if (is.na(HILOS) || HILOS < 1) stop("DMEYF_HILOS tiene que ser un entero >= 1")

if (isTRUE(config$fe$ponderar_meses)) {
  stop("ponderar_meses: true no esta implementado (se dejo apagado a proposito, ver README)")
}

PARAM_LGBM <- config$lgbm
PARAM_LGBM$num_threads <- HILOS

# Carpetas ----------------------------------------------------------------

HOME_DMEYF <- path.expand(Sys.getenv("DMEYF_HOME", "~/dmeyf"))
PATH_DATASETS <- file.path(HOME_DMEYF, "datasets")
CARPETA <- Sys.getenv("DMEYF_EXP", paste0(config$experimento, "_", PRIMIGENIA, if (RAPIDO) "_rapido"))
PATH_EXP <- file.path(HOME_DMEYF, "exp", CARPETA)
dir.create(file.path(PATH_EXP, "datos"), showWarnings = FALSE, recursive = TRUE)
setwd(PATH_EXP)

ARCH_CACHE <- "datos/dataset.fst"
ARCH_META <- "datos/meta.yaml"
ARCH_HUELLA <- "datos/huella.yaml"
ARCH_BO_LOG <- "BO_log.txt"
ARCH_WF_LOG <- "WF_log.txt"
ARCH_ELEGIDOS <- "WF_elegidos.txt"

# Utilidades --------------------------------------------------------------

memoria_libre_gb <- function() {
  # MemAvailable y no MemFree: MemFree no cuenta la cache del sistema, que se
  # libera cuando hace falta, y daria una memoria libre falsamente baja
  as.numeric(system("awk '/MemAvailable/ {print $2}' /proc/meminfo", intern = TRUE)) / 1024^2
}

ARCH_BITACORA <- paste0("bitacora_", ETAPA, SUFIJO_PARTE, ".txt")
bitacora <- function(st) {
  if (!file.exists(ARCH_BITACORA)) cat("fecha\tmemLibreGB\tmensaje\n", file = ARCH_BITACORA)
  linea <- paste0(format(Sys.time(), "%Y%m%d.%H%M%S"), "\t",
                  sprintf("%.1f", memoria_libre_gb()), "\t", st, "\n")
  cat(linea, file = ARCH_BITACORA, append = TRUE)
  cat(linea)
  flush.console()
}

minutos <- function(t0) as.numeric(difftime(Sys.time(), t0, units = "mins"))

# escribe a un temporal y renombra: nunca queda un archivo a medio escribir
fwrite_atomico <- function(x, archivo, ...) {
  tmp <- paste0(archivo, ".tmp")
  fwrite(x, tmp, ...)
  file.rename(tmp, archivo)
}
saveRDS_atomico <- function(x, archivo) {
  tmp <- paste0(archivo, ".tmp")
  saveRDS(x, tmp)
  file.rename(tmp, archivo)
}

# parte i de n de un vector de trabajos: bloques contiguos, asi cada VM del
# walk-forward arma la menor cantidad posible de datasets de folds distintos
mi_parte <- function(n_trabajos) {
  if (n_trabajos == 0) return(integer(0))
  bloque <- ceiling(seq_len(n_trabajos) * PARTE[2] / n_trabajos)   # 1..n, bloques contiguos
  which(bloque == PARTE[1])
}

# primos de 6 cifras sorteados con la primigenia, como BF_nuevo
# (generate_primes + sample con L'Ecuyer-CMRG)
sortear_primos <- function(n) {
  primos <- generate_primes(min = 100000, max = 1000000)
  set.seed(PRIMIGENIA, kind = "L'Ecuyer-CMRG")
  sample(primos, n)
}

# Meses: aritmetica sobre el periodo consecutivo (anio * 12 + mes - 1)
mes_a_per <- function(m) (m %/% 100) * 12 + (m %% 100) - 1
per_a_mes <- function(p) as.integer((p %/% 12) * 100 + (p %% 12) + 1)
rango_meses <- function(desde, hasta) per_a_mes(mes_a_per(desde):mes_a_per(hasta))

armar_particion <- function(nombre, test) {
  p_test <- mes_a_per(test)
  p_fin_train <- p_test - config$meses$gap_meses - 1
  list(
    nombre = nombre,
    test = test,
    gap = if (config$meses$gap_meses > 0) per_a_mes((p_fin_train + 1):(p_test - 1)) else integer(0),
    train = per_a_mes((p_fin_train - config$meses$ventana_meses + 1):p_fin_train)
  )
}

FOLDS <- lapply(seq_len(config$meses$folds_test), function(k) {
  armar_particion(paste0("fold", k), per_a_mes(mes_a_per(config$meses$test_fold1) - (k - 1)))
})
PROD <- armar_particion("produccion", config$meses$future)

tabla_folds <- rbindlist(lapply(c(FOLDS, list(PROD)), function(f) data.table(
  particion = f$nombre,
  entrena = paste0(min(f$train), "-", max(f$train)),
  meses_train = length(f$train),
  gap = paste(f$gap, collapse = ","),
  test = f$test
)))

# Respaldo en bucket ------------------------------------------------------
#
# Como lightgbm_bo.R: ~/dmeyf/bucket.txt tiene el nombre del bucket.
#  - al empezar, se baja del bucket lo que no este en el disco (--no-clobber):
#    una VM nueva o Spot recuperada sigue desde donde quedo
#  - los checkpoints (wf/, pred/) son inmutables: se suben con --no-clobber
#  - los archivos que esta VM modifica (su bitacora, BO_log.txt, los
#    consolidados) se suben con cp, para no pisar los de otra VM
#  - la cache de datos se sube una sola vez, al terminar la etapa datos
# Si algo falla se avisa y se sigue: el respaldo nunca corta la corrida.

ARCH_BUCKET <- file.path(HOME_DMEYF, "bucket.txt")
BUCKET <- if (file.exists(ARCH_BUCKET)) {
  sub("^gs://", "", sub("/+$", "", trimws(readLines(ARCH_BUCKET, n = 1L, warn = FALSE))))
} else ""
if (length(BUCKET) == 0 || is.na(BUCKET)) BUCKET <- ""
GS_EXP <- paste0("gs://", BUCKET, "/exp/", CARPETA)

gcloud <- function(args) {
  salida <- tryCatch(
    suppressWarnings(system2("gcloud", args, stdout = TRUE, stderr = TRUE, timeout = 3600)),
    error = function(e) structure(conditionMessage(e), status = 1L))
  estado <- attr(salida, "status")
  ok <- is.null(estado) || estado == 0L
  if (!ok) cat("ATENCION gcloud ", paste(args[1:2], collapse = " "), ": ",
               paste(tail(salida, 3), collapse = " | "), "\n", sep = "")
  ok
}

bajar_del_bucket <- function() {
  if (BUCKET == "") return(invisible(FALSE))
  ok <- gcloud(c("storage", "rsync", "--recursive", "--no-clobber",
                 GS_EXP, shQuote(PATH_EXP)))
  bitacora(paste0("Respaldo: bajado lo que faltaba de ", GS_EXP, if (!ok) " (CON ERRORES)"))
  invisible(ok)
}

subir_checkpoints <- function() {
  if (BUCKET == "") return(invisible(FALSE))
  gcloud(c("storage", "rsync", "--recursive", "--no-clobber",
           shQuote("--exclude=.*\\.tmp$|^datos/"), shQuote(PATH_EXP), GS_EXP))
}

subir_archivos <- function(archivos) {
  if (BUCKET == "") return(invisible(FALSE))
  for (f in archivos[file.exists(archivos)]) {
    gcloud(c("storage", "cp", shQuote(file.path(PATH_EXP, f)), paste0(GS_EXP, "/", f)))
  }
}

subir_datos <- function() {
  if (BUCKET == "") return(invisible(FALSE))
  gcloud(c("storage", "rsync", "--recursive", shQuote("--exclude=.*\\.tmp$"),
           shQuote(file.path(PATH_EXP, "datos")), paste0(GS_EXP, "/datos")))
}

# Inicio: configuracion, version del codigo -------------------------------

bitacora(paste0("Inicio etapa ", ETAPA, if (RAPIDO) " (MODO RAPIDO)", " | parte ", PARTE_TXT,
                " | primigenia ", PRIMIGENIA, " | hilos LightGBM ", HILOS, " | ", PATH_EXP))
if (BUCKET == "") cat("ATENCION: sin ", ARCH_BUCKET, ": no se respalda en ningun bucket\n", sep = "")
bajar_del_bucket()

# Los resultados solo se retoman si son de esta misma configuracion. La
# primera vez se guarda config_usada.yaml; despues se compara y, si cambio
# algo que afecta los resultados, se frena en vez de mezclar.
# (El corte de envios y los hilos no cambian los modelos: no cuentan.)
config_relevante <- config
config_relevante$produccion$envios <- NULL
config_relevante$produccion$cortes <- NULL
config_relevante$rapido_activo <- RAPIDO
texto_config <- as.yaml(config_relevante)
ARCH_CONFIG_USADA <- "config_usada.yaml"
if (file.exists(ARCH_CONFIG_USADA)) {
  if (!identical(paste(readLines(ARCH_CONFIG_USADA), collapse = "\n"), sub("\n$", "", texto_config))) {
    stop("La carpeta ", PATH_EXP, " es de otra configuracion (config_usada.yaml distinto).\n",
         "Para empezar de cero, movela:  mv ", PATH_EXP, " ", PATH_EXP, "_viejo", call. = FALSE)
  }
} else {
  writeLines(sub("\n$", "", texto_config), ARCH_CONFIG_USADA)
}
file.copy(ARCH_YAML, file.path(PATH_EXP, "baseline_mejorado.yaml"), overwrite = TRUE)

# version del codigo: una linea por etapa lanzada (con aviso si hay cambios sin commitear)
commit <- suppressWarnings(system2("git", c("-C", shQuote(DIR_SCRIPT), "rev-parse", "HEAD"),
                                   stdout = TRUE, stderr = FALSE))
sucio <- suppressWarnings(system2("git", c("-C", shQuote(DIR_SCRIPT), "status", "--porcelain", "--", "."),
                                  stdout = TRUE, stderr = FALSE))
ARCH_COMMIT <- paste0("commit_", ETAPA, SUFIJO_PARTE, ".txt")
cat(format(Sys.time(), "%Y%m%d.%H%M%S"), "\t", ETAPA, "\t",
    if (length(commit)) commit else "sin_git",
    if (length(sucio)) "\tCON CAMBIOS SIN COMMITEAR en segunda_competencia/" else "", "\n",
    sep = "", file = ARCH_COMMIT, append = TRUE)

cat("\nParticiones (esquema de folds de la catedra):\n")
print(tabla_folds)
fwrite(tabla_folds, "particiones.txt", sep = "\t")
cat("\n")

# Metrica -----------------------------------------------------------------

# Ganancia maxima suavizada (wf-rare): se ordena por probabilidad, se acumula
# la ganancia y se toma la media movil centrada de 1001 envios. El maximo de
# la curva suavizada es menos optimista que el maximo crudo, que cae en un
# pico de ruido. Se mide en millones (como wf-rare) y se informa tambien la
# cantidad de envios en ese maximo.
ganancia_suave <- function(prob, clase_ternaria) {
  orden <- order(-prob)   # order es estable: ante empates, el orden de las filas
  gan <- ifelse(clase_ternaria[orden] == "BAJA+2",
                config$ganancia$acierto, config$ganancia$error) / 1e6
  acum <- cumsum(gan)
  suave <- frollmean(acum, n = config$bayesiana$ventana_suavizado, align = "center", na.rm = TRUE)
  if (all(is.na(suave))) stop("el mes de test tiene menos filas que la ventana de suavizado")
  pos <- which.max(suave)
  list(ganancia = suave[pos], envios = pos, ganancia_cruda = max(acum))
}

# =========================================================================
# ETAPA datos
# =========================================================================

# Lo que define la cache: si cambia algo de esto, hay que rehacerla
huella_datos <- function() {
  as.yaml(list(
    version = 1L,
    dataset = config$dataset,
    primigenia = PRIMIGENIA,
    rapido_clientes = if (RAPIDO) config$clientes else NULL,
    fe = config$fe,
    undersampling = config$undersampling,
    meses = config$meses
  ))
}

huella_coincide <- function() {
  file.exists(ARCH_HUELLA) &&
    identical(paste(readLines(ARCH_HUELLA), collapse = "\n"), sub("\n$", "", huella_datos()))
}

etapa_datos <- function() {
  t0 <- Sys.time()
  if (file.exists(ARCH_CACHE) && file.exists(ARCH_HUELLA)) {
    if (!huella_coincide()) {
      stop("datos/ tiene una cache de otra configuracion. Borrala para rehacerla: rm -r ",
           file.path(PATH_EXP, "datos"), call. = FALSE)
    }
    bitacora("datos: la cache ya existe y es de esta configuracion, no se rehace")
    return(invisible())
  }

  bitacora("datos: lectura START")
  dataset <- fread(file.path(PATH_DATASETS, config$dataset), integer64 = "double")
  bitacora(paste0("datos: lectura END ", nrow(dataset), " filas x ", ncol(dataset), " columnas"))

  if (RAPIDO) {
    # muestra de clientes: con toda su historia, asi lags y media historica son reales
    set.seed(PRIMIGENIA, kind = "L'Ecuyer-CMRG")
    clientes <- sample(sort(unique(dataset$numero_de_cliente)), config$clientes)
    dataset <- dataset[numero_de_cliente %in% clientes]
    gc(full = TRUE, verbose = FALSE)
    bitacora(paste0("datos: MODO RAPIDO, muestra de ", config$clientes, " clientes, ", nrow(dataset), " filas"))
  }

  # el orden por cliente y mes es la base de todo lo que sigue: lags por
  # observacion, media historica y el sorteo de azar (reproducible)
  setorder(dataset, numero_de_cliente, foto_mes)
  if (anyDuplicated(dataset, by = c("numero_de_cliente", "foto_mes"))) {
    stop("hay filas repetidas de numero_de_cliente y foto_mes")
  }

  # --- clase_ternaria: el mismo algoritmo de BF_nuevo ---------------------
  dsimple <- dataset[, list(
    pos = .I,
    numero_de_cliente,
    periodo0 = as.integer(foto_mes / 100) * 12 + foto_mes %% 100)]
  setorder(dsimple, numero_de_cliente, periodo0)
  periodo_ultimo <- dsimple[, max(periodo0)]
  periodo_anteultimo <- periodo_ultimo - 1
  dsimple[, c("periodo1", "periodo2") :=
            shift(periodo0, n = 1:2, fill = NA, type = "lead"), numero_de_cliente]
  dsimple[periodo0 < periodo_anteultimo, clase_ternaria := "CONTINUA"]
  dsimple[periodo0 < periodo_ultimo &
            (is.na(periodo1) | periodo0 + 1 < periodo1),
          clase_ternaria := "BAJA+1"]
  dsimple[periodo0 < periodo_anteultimo & (periodo0 + 1 == periodo1)
          & (is.na(periodo2) | periodo0 + 2 < periodo2),
          clase_ternaria := "BAJA+2"]
  setorder(dsimple, pos)
  dataset[, clase_ternaria := dsimple$clase_ternaria]
  rm(dsimple)

  clase_mes <- dcast(dataset[, .N, list(foto_mes, clase_ternaria)],
                     foto_mes ~ clase_ternaria, value.var = "N", fill = 0)
  fwrite(clase_mes, "datos/clase_por_mes.txt", sep = "\t")
  cat("Clase ternaria por mes:\n"); print(clase_mes)
  bitacora("datos: clase_ternaria")

  # --- borrar las 3 variables que cambian de medicion en 202010 -----------
  borrar <- unlist(config$fe$borrar)
  faltan <- setdiff(borrar, colnames(dataset))
  if (length(faltan)) cat("ATENCION: no existen (no se borran):", paste(faltan, collapse = ", "), "\n")
  borrar <- intersect(borrar, colnames(dataset))
  if (length(borrar)) dataset[, (borrar) := NULL]
  bitacora(paste0("datos: borradas ", paste(borrar, collapse = ", "),
                  if (length(faltan)) paste0(" | NO EXISTEN: ", paste(faltan, collapse = ", "))))

  # --- data quality: el mismo que el baseline -----------------------------
  # en cada foto_mes, una variable con todos sus valores en cero y ningun NA
  # pasa a NA (ej. ccajas_depositos en 202105): es un dato faltante, no un cero
  campos_excluidos <- c("numero_de_cliente", "foto_mes", "clase_ternaria")
  campos_dq <- setdiff(colnames(dataset), campos_excluidos)
  campos_dq <- campos_dq[sapply(dataset[, ..campos_dq], is.numeric)]
  correcciones <- list()
  for (mes in sort(unique(dataset$foto_mes))) {
    filas <- which(dataset$foto_mes == mes)
    for (campo in campos_dq) {
      x <- dataset[[campo]][filas]
      if (!anyNA(x) && all(x == 0)) {
        set(dataset, i = filas, j = campo, value = NA)
        correcciones[[length(correcciones) + 1]] <- data.table(foto_mes = mes, variable = campo, filas = length(filas))
      }
    }
  }
  correcciones <- rbindlist(correcciones)
  if (nrow(correcciones) > 0) fwrite(correcciones, "datos/data_quality_correcciones.txt", sep = "\t")
  bitacora(paste0("datos: data quality, ", nrow(correcciones), " variables-mes pasadas a NA"))

  # --- FE intrames --------------------------------------------------------
  if (isTRUE(config$fe$intrames)) fe_intrames(dataset)

  # --- variables a las que se les calculan lags y media historica ---------
  # todas las numericas (incluidas las nuevas), menos las de identificacion
  campos_lag <- setdiff(colnames(dataset), campos_excluidos)
  campos_lag <- campos_lag[sapply(dataset[, ..campos_lag], is.numeric)]

  # --- undersampling ANTES de los lags (memoria) --------------------------
  # azar se sortea con la primigenia sobre todas las filas (ordenadas por
  # cliente y mes, asi el sorteo es reproducible). Se guardan:
  #  - meses de entrenamiento de algun fold o de produccion: todas las
  #    BAJA+1 y BAJA+2 y los CONTINUA con azar <= 0.10
  #  - meses de test y el futuro: enteros
  # El dataset con ~1.700 columnas de 4,7 M de filas no entra en RAM; con
  # el undersampling queda ~1 M de filas.
  set.seed(PRIMIGENIA, kind = "L'Ecuyer-CMRG")
  dataset[, azar := runif(.N)]

  meses_train <- sort(unique(unlist(lapply(c(FOLDS, list(PROD)), `[[`, "train"))))
  meses_enteros <- sort(unique(c(sapply(FOLDS, `[[`, "test"), PROD$test)))
  marca <- dataset$foto_mes %in% meses_enteros |
    (dataset$foto_mes %in% meses_train &
       (dataset$clase_ternaria %in% c("BAJA+1", "BAJA+2") | dataset$azar <= config$undersampling))
  idx <- which(marca)
  rm(marca)
  bitacora(paste0("datos: undersampling, se guardan ", length(idx), " de ", nrow(dataset), " filas | ",
                  "meses train ", min(meses_train), "-", max(meses_train), " | enteros ",
                  paste(meses_enteros, collapse = ",")))

  salida <- dataset[idx]
  n_nuevas <- length(campos_lag) * (2 * length(config$fe$lags) +
                                      isTRUE(config$fe$media_hist) + 2 * isTRUE(config$fe$intervalo_pred))
  setalloccol(salida, ncol(salida) + n_nuevas + 16L)

  cli <- dataset$numero_de_cliente

  # --- lags y deltas, por observacion --------------------------------------
  # El lag k de la fila i es la fila i-k si es del mismo cliente (el dataset
  # esta ordenado por cliente y mes): es exactamente shift(x, k) by cliente,
  # como el baseline, pero se calcula solo para las filas guardadas y con
  # toda la historia del cliente. Los NA del lag 12 quedan NA: imputarlos o
  # sacar esas filas empeoro (FE historico E3).
  t1 <- Sys.time()
  lags <- as.integer(unlist(config$fe$lags))
  origen <- lapply(lags, function(k) {
    src <- idx - k
    ok <- src >= 1L
    ok[ok] <- cli[src[ok]] == cli[idx[ok]]
    src[!ok] <- NA_integer_
    src
  })
  for (j in seq_along(lags)) {
    for (campo in campos_lag) {
      set(salida, j = paste0(campo, "_lag", lags[j]), value = dataset[[campo]][origen[[j]]])
    }
  }
  for (j in seq_along(lags)) {
    for (campo in campos_lag) {
      set(salida, j = paste0(campo, "_delta", lags[j]),
          value = salida[[campo]] - salida[[paste0(campo, "_lag", lags[j])]])
    }
  }
  rm(origen)
  bitacora(paste0("datos: lags y deltas ", paste(lags, collapse = ","), " de ", length(campos_lag),
                  " variables en ", round(minutos(t1), 1), " min | ", ncol(salida), " columnas"))

  # --- media historica + intervalo de prediccion (Exp_24) ------------------
  if (isTRUE(config$fe$media_hist) || isTRUE(config$fe$intervalo_pred)) {
    t1 <- Sys.time()
    agregar_media_hist(dataset, salida, idx, campos_lag)
    bitacora(paste0("datos: media historica / intervalo de prediccion en ",
                    round(minutos(t1), 1), " min | ", ncol(salida), " columnas"))
    if (RAPIDO) verificar_media_hist(dataset, salida, idx, campos_lag)
    # en la corrida real, 3 variables de montos grandes: ahi es donde se veria
    # un problema de precision en S2 (saldos de 1e7 al cuadrado)
    else verificar_media_hist(dataset, salida, idx,
                              intersect(c("mcuentas_saldo", "mpasivos_margen", "Visa_msaldototal"), campos_lag))
  }

  rm(dataset, cli)
  gc(full = TRUE, verbose = FALSE)
  bitacora("datos: dataset completo liberado")

  # --- cache ---------------------------------------------------------------
  write_fst(salida, paste0(ARCH_CACHE, ".tmp"), compress = 50)
  file.rename(paste0(ARCH_CACHE, ".tmp"), ARCH_CACHE)
  meta <- list(
    filas = nrow(salida),
    columnas = ncol(salida),
    columnas_para_entrenar = ncol(salida) - 2L,   # sin clase_ternaria ni azar
    campos_lag = length(campos_lag),
    borradas = borrar,
    no_existian = faltan,
    minutos = round(minutos(t0), 1)
  )
  writeLines(sub("\n$", "", as.yaml(meta)), ARCH_META)
  writeLines(sub("\n$", "", huella_datos()), ARCH_HUELLA)
  fwrite(data.table(columna = colnames(salida)), "datos/columnas.txt")
  bitacora(paste0("datos: cache grabada, ", nrow(salida), " filas x ", ncol(salida),
                  " columnas (", round(file.size(ARCH_CACHE) / 1024^3, 2), " GB) en ",
                  round(minutos(t0), 1), " min"))
  subir_datos()
  rm(salida)
  gc(full = TRUE, verbose = FALSE)
}

# FE intrames: ~20 variables nuevas, solo con las columnas que existan.
# Experimento FE intrames: +4,6 M, gano en 6/6 primigenias.
fe_intrames <- function(dataset) {
  existe <- function(cols) intersect(cols, colnames(dataset))
  # suma ignorando NA; NA solo si todos los terminos son NA
  # (un cliente sin Master tiene NA en Master_*: el total es lo de Visa)
  suma <- function(cols) {
    cols <- existe(cols)
    if (length(cols) == 0) return(NULL)
    m <- as.matrix(dataset[, ..cols])
    s <- rowSums(m, na.rm = TRUE)
    s[rowSums(!is.na(m)) == 0] <- NA
    s
  }
  maximo <- function(cols) {
    cols <- existe(cols)
    if (length(cols) == 0) return(NULL)
    do.call(pmax, c(unname(as.list(dataset[, ..cols])), na.rm = TRUE))
  }
  # ratio: NA si el denominador es 0 o NA
  ratio <- function(num, den) {
    if (is.null(num) || is.null(den)) return(NULL)
    r <- num / den
    r[is.na(den) | den == 0] <- NA
    r
  }
  nuevas <- list()
  agregar <- function(nombre, valor) {
    if (is.null(valor)) cat("ATENCION: no se crea", nombre, "(faltan columnas)\n")
    else nuevas[[nombre]] <<- valor
  }

  # totales Visa + Master
  for (v in c("msaldototal", "mlimitecompra", "mconsumototal", "mpagado", "mpagominimo", "cconsumos")) {
    agregar(paste0("vm_", v), suma(paste0(c("Master_", "Visa_"), v)))
  }
  # la peor situacion entre las dos tarjetas
  for (v in c("delinquency", "status", "Finiciomora")) {
    agregar(paste0("vm_", v, "_max"), maximo(paste0(c("Master_", "Visa_"), v)))
  }
  agregar("vm_ratio_saldo_limite", ratio(nuevas$vm_msaldototal, nuevas$vm_mlimitecompra))
  agregar("vm_ratio_consumo_limite", ratio(nuevas$vm_mconsumototal, nuevas$vm_mlimitecompra))
  agregar("vm_ratio_pagado_saldo", ratio(nuevas$vm_mpagado, nuevas$vm_msaldototal))
  agregar("vm_ratio_minimo_saldo", ratio(nuevas$vm_mpagominimo, nuevas$vm_msaldototal))

  # ctrx_quarter son las transacciones del trimestre: un cliente con 1 o 2
  # meses de antiguedad no llego a juntar 3 meses. Se lleva a trimestre
  # completo. Fue la variable n.o 1 del experimento de FE intrames.
  if (all(c("ctrx_quarter", "cliente_antiguedad") %in% colnames(dataset))) {
    agregar("ctrx_quarter_norm",
            dataset$ctrx_quarter * 3 / pmin(pmax(dataset$cliente_antiguedad, 1), 3))
  } else agregar("ctrx_quarter_norm", NULL)

  agregar("mpayroll_total", suma(c("mpayroll", "mpayroll2")))
  if ("cliente_edad" %in% colnames(dataset)) {
    agregar("mpayroll_total_sobre_edad", ratio(nuevas$mpayroll_total, dataset$cliente_edad))
  } else agregar("mpayroll_total_sobre_edad", NULL)

  # patrimonio: saldos de cuentas + plazos fijos + inversiones
  agregar("m_patrimonio", suma(c(
    "mcuenta_corriente", "mcuenta_corriente_adicional", "mcaja_ahorro",
    "mcaja_ahorro_adicional", "mcaja_ahorro_dolares",
    "mplazo_fijo_pesos", "mplazo_fijo_dolares",
    "minversion1_pesos", "minversion1_dolares", "minversion2")))
  agregar("m_prestamos_total", suma(c("mprestamos_personales", "mprestamos_prendarios", "mprestamos_hipotecarios")))
  agregar("m_comisiones_total", suma(c("mcomisiones_mantenimiento", "mcomisiones_otras")))
  agregar("c_transacciones_total", suma(c(
    "ctarjeta_debito_transacciones", "ctarjeta_visa_transacciones", "ctarjeta_master_transacciones",
    "ccallcenter_transacciones", "chomebanking_transacciones", "ccajas_transacciones",
    "catm_trx", "catm_trx_other", "cmobile_app_trx")))   # cmobile_app_trx ya no existe: se omite
  if (!is.null(nuevas$m_patrimonio) && !is.null(nuevas$m_prestamos_total)) {
    # sin prestamos (NA) el patrimonio neto es el patrimonio
    agregar("m_patrimonio_neto", nuevas$m_patrimonio - fifelse(is.na(nuevas$m_prestamos_total), 0, nuevas$m_prestamos_total))
  } else agregar("m_patrimonio_neto", NULL)

  for (nombre in names(nuevas)) set(dataset, j = nombre, value = nuevas[[nombre]])
  bitacora(paste0("datos: FE intrames, ", length(nuevas), " variables nuevas: ",
                  paste(names(nuevas), collapse = ", ")))
}

# Media historica + intervalo de prediccion (Exp_24 de German Reintgen,
# funcion agregar_intervalo_prediccion). Para cada variable y cliente, con
# los meses ANTERIORES (sin el actual) y n = cantidad de valores no-NA:
#   _media_hist = media de los valores previos        (NA si n < 1)
#   _pred_inf / _pred_sup = media -/+ t(0,975; n-1) * sd * sqrt(1 + 1/n)   (NA si n < 2)
# Misma formula que German, incluido sd = sqrt(max((S2 - n media^2)/(n-1), 0)).
#
# Vectorizado, sin "by = numero_de_cliente" (lento con 4,7 M de filas):
#  - n previos: suma acumulada global de !is.na(x), restando la del inicio
#    del cliente. Son enteros: la resta es exacta.
#  - S1 y S2 (suma de x y de x^2): frollsum adaptativo con ventana = posicion
#    de la fila dentro del cliente, o sea la suma acumulada DENTRO del
#    cliente. No se usa la suma acumulada global menos el inicio del cliente
#    porque con x^2 (saldos de 1e7 al cuadrado) la suma global llega a 1e20
#    y el redondeo de esa resta es mayor que la varianza de un cliente.
#    algo = "exact" suma cada ventana por separado (no arrastra errores).
#  - el "previo" de la fila i es el acumulado de la fila i-1 si es del mismo
#    cliente, y 0 si es la primera fila del cliente (= shift(..., fill = 0)).
agregar_media_hist <- function(dataset, salida, idx, campos) {
  cli <- dataset$numero_de_cliente
  pos_cliente <- rowid(cli)                    # 1, 2, ... dentro de cada cliente
  ini <- seq_along(cli) - pos_cliente + 1L     # primera fila del cliente
  idx_prev <- idx - 1L
  tiene_prev <- pos_cliente[idx] > 1L
  alpha <- 1 - config$fe$nivel_confianza

  for (campo in campos) {
    x <- as.numeric(dataset[[campo]])
    no_na <- !is.na(x)
    xn <- x
    xn[!no_na] <- 0

    cnt0 <- c(0L, cumsum(no_na))                 # cnt0[i] = no-NA en filas 1..i-1
    n <- cnt0[idx] - cnt0[ini[idx]]              # no-NA previos del mismo cliente

    s1 <- frollsum(xn, n = pos_cliente, adaptive = TRUE, algo = "exact")
    s2 <- frollsum(xn * xn, n = pos_cliente, adaptive = TRUE, algo = "exact")
    s1p <- numeric(length(idx)); s1p[tiene_prev] <- s1[idx_prev[tiene_prev]]
    s2p <- numeric(length(idx)); s2p[tiene_prev] <- s2[idx_prev[tiene_prev]]
    rm(s1, s2, xn, x, no_na)

    media <- ifelse(n >= 1, s1p / n, NA_real_)
    if (isTRUE(config$fe$media_hist)) set(salida, j = paste0(campo, "_media_hist"), value = media)
    if (isTRUE(config$fe$intervalo_pred)) {
      var_ <- ifelse(n >= 2, pmax((s2p - n * media^2) / (n - 1), 0), NA_real_)
      df <- ifelse(n >= 2, n - 1, NA_real_)
      margen <- qt(1 - alpha / 2, df) * sqrt(var_) * sqrt(1 + 1 / n)
      set(salida, j = paste0(campo, "_pred_inf"), value = media - margen)
      set(salida, j = paste0(campo, "_pred_sup"), value = media + margen)
    }
  }
  invisible(salida)
}

# Verificacion de la media historica:
#  1. contra la funcion original de German (by = numero_de_cliente) en las
#     columnas pedidas, con tolerancia (las sumas en otro orden redondean
#     distinto: no puede dar igual byte a byte)
#  2. a mano: 3 clientes, la media de sus meses anteriores
# Resultado en datos/verificacion_media_hist.txt. Si no coincide, frena.
verificar_media_hist <- function(dataset, salida, idx, campos) {
  t1 <- Sys.time()
  alpha <- 1 - config$fe$nivel_confianza
  ref <- dataset[, c("numero_de_cliente", "foto_mes", campos), with = FALSE]
  for (campo in campos) {
    # --- copia textual del cuerpo de agregar_intervalo_prediccion (Exp_24) ---
    ref[, c("m_ref", "inf_ref", "sup_ref") := {
      x   <- get(campo)
      xn  <- replace(x, is.na(x), 0)
      x2n <- replace(x^2, is.na(x), 0)
      cnt <- cumsum(!is.na(x))
      s1  <- cumsum(xn)
      s2  <- cumsum(x2n)
      cnt_prev <- shift(cnt, 1, fill = 0)
      s1_prev  <- shift(s1,  1, fill = 0)
      s2_prev  <- shift(s2,  1, fill = 0)
      media  <- ifelse(cnt_prev >= 1, s1_prev / cnt_prev, NA_real_)
      var_   <- ifelse(cnt_prev >= 2, pmax((s2_prev - cnt_prev * media^2) / (cnt_prev - 1), 0), NA_real_)
      sd_    <- sqrt(var_)
      df     <- ifelse(cnt_prev >= 2, cnt_prev - 1, NA_real_)
      tcrit  <- qt(1 - alpha / 2, df)
      margen <- tcrit * sd_ * sqrt(1 + 1 / cnt_prev)
      list(media, media - margen, media + margen)
    }, by = numero_de_cliente]
    comparar <- function(nuestro, suyo, que) {
      suyo <- suyo[idx]
      if (!identical(is.na(nuestro), is.na(suyo))) stop("media historica: NA distintos en ", campo, que)
      escala <- abs(suyo) + 1
      dif <- max(c(0, abs(nuestro - suyo)[!is.na(suyo)] / escala[!is.na(suyo)]))
      if (dif > 1e-6) stop("media historica: ", campo, que, " difiere de Exp_24 (", dif, ")")
      dif
    }
    d <- c(
      if (isTRUE(config$fe$media_hist)) comparar(salida[[paste0(campo, "_media_hist")]], ref$m_ref, "_media_hist"),
      if (isTRUE(config$fe$intervalo_pred)) c(
        comparar(salida[[paste0(campo, "_pred_inf")]], ref$inf_ref, "_pred_inf"),
        comparar(salida[[paste0(campo, "_pred_sup")]], ref$sup_ref, "_pred_sup")))
    cat(sprintf("verificacion Exp_24 %-40s dif. relativa maxima %.2e\n", campo, max(d)),
        file = "datos/verificacion_media_hist.txt", append = TRUE)
  }

  # a mano: 3 clientes con historia, la media de los meses anteriores
  if (isTRUE(config$fe$media_hist)) {
    # una variable de montos, que varia mes a mes (active_quarter casi siempre es 1)
    campo <- if ("mcuentas_saldo" %in% campos) "mcuentas_saldo" else campos[1]
    set.seed(PRIMIGENIA, kind = "L'Ecuyer-CMRG")
    filas <- sample(which(salida$foto_mes == max(salida$foto_mes)), 3)
    for (f in filas) {
      c0 <- salida$numero_de_cliente[f]; m0 <- salida$foto_mes[f]
      previos <- dataset[numero_de_cliente == c0 & foto_mes < m0][[campo]]
      a_mano <- if (sum(!is.na(previos)) >= 1) mean(previos, na.rm = TRUE) else NA_real_
      nuestro <- salida[[paste0(campo, "_media_hist")]][f]
      ok <- (is.na(a_mano) && is.na(nuestro)) || isTRUE(abs(a_mano - nuestro) <= 1e-9 * (abs(a_mano) + 1))
      cat(sprintf("a mano: cliente %s mes %s %s: media de %d meses previos = %s | %s_media_hist = %s | %s\n",
                  c0, m0, campo, sum(!is.na(previos)), format(a_mano, digits = 12), campo,
                  format(nuestro, digits = 12), if (ok) "OK" else "DISTINTO"),
          file = "datos/verificacion_media_hist.txt", append = TRUE)
      if (!ok) stop("media historica: el calculo a mano no coincide (cliente ", c0, ")")
    }
  }
  bitacora(paste0("datos: media historica verificada contra Exp_24 en ", length(campos),
                  " variables y a mano en 3 clientes (", round(minutos(t1), 1), " min)"))
}

# =========================================================================
# Datos de cada particion
# =========================================================================

CACHE <- NULL
cargar_cache <- function() {
  if (!is.null(CACHE)) return(CACHE)
  if (!file.exists(ARCH_CACHE)) stop("No esta la cache ", file.path(PATH_EXP, ARCH_CACHE),
                                     ": correr antes DMEYF_ETAPA=datos", call. = FALSE)
  if (!huella_coincide()) stop("La cache de datos/ es de otra configuracion", call. = FALSE)
  bitacora("cache: lectura START")
  CACHE <<- read_fst(ARCH_CACHE, as.data.table = TRUE)
  bitacora(paste0("cache: lectura END ", nrow(CACHE), " filas x ", ncol(CACHE), " columnas"))
  CACHE
}
liberar_cache <- function() {
  CACHE <<- NULL
  gc(full = TRUE, verbose = FALSE)
}

# campos para entrenar: todo menos la clase y azar. Como BF_nuevo, quedan
# numero_de_cliente y foto_mes.
campos_buenos <- function(dt) setdiff(colnames(dt), c("clase_ternaria", "azar"))

# arma el lgb.Dataset de entrenamiento y la matriz de test de una particion
#  - entrenamiento: los meses de la ventana, todas las BAJA+1/BAJA+2 y los
#    CONTINUA con azar <= 0.10 (el mismo azar en todos los folds y produccion)
#  - test: el mes entero
# BAJA+1 y BAJA+2 son la clase positiva, como BF_nuevo; sin pesos.
armar_particion_datos <- function(part) {
  dt <- cargar_cache()
  campos <- campos_buenos(dt)
  filas_train <- which(dt$foto_mes %in% part$train &
                         (dt$clase_ternaria %in% c("BAJA+1", "BAJA+2") | dt$azar <= config$undersampling))
  filas_test <- which(dt$foto_mes == part$test)

  meses_vistos <- sort(unique(dt$foto_mes[filas_train]))
  if (!identical(as.integer(meses_vistos), as.integer(sort(part$train)))) {
    stop(part$nombre, ": los meses de entrenamiento no son los esperados (",
         paste(meses_vistos, collapse = ","), ")")
  }
  if (length(filas_test) == 0) stop(part$nombre, ": no hay filas del mes ", part$test)

  y <- as.integer(dt$clase_ternaria[filas_train] %in% c("BAJA+1", "BAJA+2"))
  dtrain <- lgb.Dataset(
    data = data.matrix(dt[filas_train, ..campos]),
    label = y,
    params = list(max_bin = PARAM_LGBM$max_bin, feature_pre_filter = FALSE,
                  num_threads = HILOS, verbosity = -1L),
    free_raw_data = TRUE
  )
  lgb.Dataset.construct(dtrain)
  gc(full = TRUE, verbose = FALSE)

  datos <- list(
    dtrain = dtrain,
    Xtest = data.matrix(dt[filas_test, ..campos]),
    clase_test = dt$clase_ternaria[filas_test],
    cliente_test = dt$numero_de_cliente[filas_test],
    n_train = length(filas_train),
    columnas = length(campos)
  )
  tab <- dt[filas_train, .N, clase_ternaria]
  bitacora(paste0(part$nombre, ": entrena ", min(part$train), "-", max(part$train),
                  " (", length(part$train), " meses, ", length(filas_train), " filas: ",
                  paste(tab$clase_ternaria, tab$N, sep = "=", collapse = " "), ") | ",
                  "test ", part$test, " (", length(filas_test), " filas) | ", length(campos), " columnas"))
  datos
}

entrenar_y_predecir <- function(hp, semilla, datos) {
  param <- modifyList(PARAM_LGBM, hp)
  param$num_iterations <- as.integer(param$num_iterations)
  param$num_leaves <- as.integer(param$num_leaves)
  param$seed <- semilla
  modelo <- lgb.train(params = param, data = datos$dtrain, verbose = -1L)
  prob <- predict(modelo, datos$Xtest)
  list(prob = prob, modelo = modelo)
}

HP_NOMBRES <- names(config$bayesiana$hs)
hp_de_fila <- function(fila) {
  hp <- as.list(fila[, HP_NOMBRES, with = FALSE])
  for (h in HP_NOMBRES) if (is_entero(h)) hp[[h]] <- as.integer(hp[[h]])
  hp
}
is_entero <- function(h) {
  b <- config$bayesiana$hs[[h]]
  is.integer(b$min) && is.integer(b$max) && !isTRUE(b$log)
}

# =========================================================================
# ETAPA bo
# =========================================================================

N_EVALS <- config$bayesiana$init + config$bayesiana$iteraciones

leer_bo_log <- function() {
  if (!file.exists(ARCH_BO_LOG)) return(data.table())
  log <- fread(ARCH_BO_LOG, sep = "\t", colClasses = list(character = c("metricas_maldicion", "envios_maldicion", "semillas")))
  log[!is.na(minutos)]   # una linea a medio escribir no tiene minutos
}

# una linea por evaluacion, escrita en el momento: hiperparametros, metrica
# (la peor de la maldicion), envios, todos los valores de la maldicion y minutos.
# Los numeros con 17 digitos: al releerlos son exactamente los mismos.
loguear_bo <- function(reg) {
  num <- function(x) if (is.numeric(x) && !is.integer(x)) sprintf("%.17g", x) else as.character(x)
  if (!file.exists(ARCH_BO_LOG)) cat(paste(c("fecha", names(reg)), collapse = "\t"), "\n", sep = "", file = ARCH_BO_LOG)
  cat(paste(c(format(Sys.time(), "%Y%m%d.%H%M%S"), sapply(reg, num)), collapse = "\t"), "\n",
      sep = "", file = ARCH_BO_LOG, append = TRUE)
}

etapa_bo <- function() {
  log_previo <- leer_bo_log()
  if (nrow(log_previo) >= N_EVALS) {
    bitacora(paste0("bo: BO_log.txt ya tiene ", nrow(log_previo), " evaluaciones, se saltea la bayesiana"))
    post_bo()
    return(invisible())
  }
  if (nrow(log_previo) > 0) bitacora(paste0("bo: se retoman ", nrow(log_previo), " evaluaciones de BO_log.txt"))

  part <- FOLDS[[config$meses$fold_bo]]
  datos <- armar_particion_datos(part)
  liberar_cache()   # la bayesiana solo necesita la matriz de su fold

  # semillas: kmaldicion x ksemillerio primos sorteados con la primigenia (BF_nuevo / wf-rare)
  ks <- config$bayesiana$ksemillerio
  km <- config$bayesiana$kmaldicion
  semillas_bo <- sortear_primos(km * ks)
  bitacora(paste0("bo: semillas ", paste(semillas_bo, collapse = ", ")))

  giter <- 0L
  mejor <- -Inf     # GLOBAL_metrica_mayor de la plantilla

  # Estimar_lightgbm de wf-rare: con la primera semilla; si supera al mejor
  # hasta el momento, se re-entrena con kmaldicion - 1 semillas mas y se
  # queda con el PEOR valor (la maldicion del ganador: un punto que gana
  # con una semilla suele haber tenido suerte)
  estimar <- function(xs) {
    giter <<- giter + 1L

    # replay: si la evaluacion ya esta en el log, se devuelve sin entrenar
    if (giter <= nrow(log_previo)) {
      fila <- log_previo[giter]
      for (h in HP_NOMBRES) {
        if (!isTRUE(all.equal(as.numeric(xs[[h]]), as.numeric(fila[[h]]), tolerance = 1e-12))) {
          stop("bo: la evaluacion ", giter, " no coincide con BO_log.txt (", h, " = ", xs[[h]],
               " vs ", fila[[h]], "). El log es de otra corrida.", call. = FALSE)
        }
      }
      if (fila$metrica > mejor) mejor <<- fila$metrica
      cat("bo: evaluacion", giter, "retomada del log, metrica", fila$metrica, "\n")
      set.seed(PRIMIGENIA, kind = "L'Ecuyer-CMRG")
      return(list(metrica = fila$metrica))
    }

    t0 <- Sys.time()
    hp <- xs[HP_NOMBRES]
    una <- function(i) {
      sem <- semillas_bo[((i - 1) * ks + 1):(i * ks)]
      prob <- 0
      for (s in sem) prob <- prob + entrenar_y_predecir(hp, s, datos)$prob
      ganancia_suave(prob, datos$clase_test)
    }
    res <- list(una(1))
    if (res[[1]]$ganancia > mejor && km > 1) {
      for (i in 2:km) res[[i]] <- una(i)
    }
    metricas <- sapply(res, `[[`, "ganancia")
    envios <- sapply(res, `[[`, "envios")
    peor <- which.min(metricas)
    metrica <- metricas[peor]
    if (metrica > mejor) mejor <<- metrica

    reg <- c(list(iter = giter), hp, list(
      metrica = metrica,
      envios = envios[peor],
      metricas_maldicion = paste(sprintf("%.17g", metricas), collapse = ";"),
      envios_maldicion = paste(envios, collapse = ";"),
      semillas = paste(semillas_bo[seq_len(length(res) * ks)], collapse = ";"),
      columnas = datos$columnas,
      registros_train = datos$n_train,
      registros_test = nrow(datos$Xtest),
      minutos = round(minutos(t0), 3)
    ))
    loguear_bo(reg)
    bitacora(sprintf("bo: evaluacion %d/%d | %s | ganancia %.3f M (%s) en %d envios | %.1f min",
                     giter, N_EVALS, paste(names(hp), sapply(hp, format, digits = 6), sep = "=", collapse = " "),
                     metrica, paste(sprintf("%.2f", metricas), collapse = ";"),
                     envios[peor], minutos(t0)))
    subir_archivos(c(ARCH_BO_LOG, ARCH_BITACORA))
    set.seed(PRIMIGENIA, kind = "L'Ecuyer-CMRG")  # como la plantilla: replay identico
    list(metrica = metrica)
  }

  # dominio: los valores que recibe LightGBM
  # espacio de busqueda: lo que mueve la bayesiana (el exponente si log: true)
  hs <- config$bayesiana$hs
  dominio <- do.call(ps, lapply(setNames(HP_NOMBRES, HP_NOMBRES), function(h) {
    if (is_entero(h)) p_int(lower = hs[[h]]$min, upper = hs[[h]]$max)
    else p_dbl(lower = hs[[h]]$min, upper = hs[[h]]$max)
  }))
  espacio <- do.call(ps, lapply(setNames(HP_NOMBRES, HP_NOMBRES), function(h) {
    if (is_entero(h)) p_int(lower = hs[[h]]$min, upper = hs[[h]]$max)
    else if (isTRUE(hs[[h]]$log)) p_dbl(lower = log10(hs[[h]]$min), upper = log10(hs[[h]]$max),
                                        trafo = function(x) 10^x)
    else p_dbl(lower = hs[[h]]$min, upper = hs[[h]]$max)
  }))

  objetivo <- ObjectiveRFun$new(
    fun = estimar,
    domain = dominio,
    codomain = ps(metrica = p_dbl(tags = "maximize")),
    id = "BO_lightgbm"
  )
  instancia <- OptimInstanceBatchSingleCrit$new(
    objective = objetivo,
    search_space = espacio,
    terminator = trm("evals", n_evals = N_EVALS)
  )
  # como BF_nuevo: kriging + expected improvement
  surrogate <- srlrn(lrn("regr.km",
                         optim.method = "BFGS",
                         nugget.estim = TRUE,     # la ganancia es ruidosa
                         control = list(trace = FALSE)))
  optimizador <- opt("mbo",
    loop_function = bayesopt_ego,
    surrogate = surrogate,
    acq_function = acqf("ei"),
    acq_optimizer = acqo(opt("random_search", batch_size = 1000),
                         terminator = trm("evals", n_evals = 1000)),
    args = list(init_design_size = config$bayesiana$init)
  )

  bitacora(paste0("bo: START ", config$bayesiana$init, " + ", config$bayesiana$iteraciones,
                  " = ", N_EVALS, " evaluaciones, fold ", config$meses$fold_bo, " (test ", part$test, ")"))
  set.seed(PRIMIGENIA, kind = "L'Ecuyer-CMRG")
  lgr::get_logger("mlr3")$set_threshold("warn")
  lgr::get_logger("bbotk")$set_threshold("warn")
  optimizador$optimize(instancia)
  bitacora(paste0("bo: END ", nrow(instancia$archive$data), " evaluaciones"))

  rm(datos); gc(full = TRUE, verbose = FALSE)
  post_bo()
}

# top de la bayesiana y aviso de bordes
post_bo <- function() {
  log <- leer_bo_log()[seq_len(N_EVALS)]
  setorder(log, -metrica, iter)
  log[, rank_bo := .I]
  fwrite(log[seq_len(min(config$wf$top_bo, .N))], "BO_top.txt", sep = "\t")
  cat("\nTop de la bayesiana (ganancia suavizada en millones, peor de la maldicion):\n")
  print(log[seq_len(min(config$wf$top_bo, .N)), c("rank_bo", "iter", HP_NOMBRES, "metrica", "envios", "metricas_maldicion"), with = FALSE])

  # Aviso de bordes: la catedra recomienda ampliar el rango si los mejores
  # quedan pegados a un borde. Se mide en la escala de busqueda (en
  # min_sum_hessian_in_leaf, sobre el exponente).
  avisos <- character(0)
  hs <- config$bayesiana$hs
  for (r in seq_len(min(config$wf$top_prod, nrow(log)))) {
    for (h in HP_NOMBRES) {
      v <- log[[h]][r]; lo <- hs[[h]]$min; hi <- hs[[h]]$max
      if (isTRUE(hs[[h]]$log)) { v <- log10(v); lo <- log10(lo); hi <- log10(hi) }
      rel <- (v - lo) / (hi - lo)
      if (rel < config$bayesiana$aviso_borde || rel > 1 - config$bayesiana$aviso_borde) {
        avisos <- c(avisos, sprintf("puesto %d de la BO (iter %d): %s = %s esta a %.1f %% del borde %s",
                                    r, log$iter[r], h, format(log[[h]][r], digits = 6),
                                    100 * min(rel, 1 - rel), if (rel < 0.5) "inferior" else "superior"))
      }
    }
  }
  if (length(avisos)) {
    for (a in avisos) bitacora(paste0("bo: AVISO DE BORDE: ", a))
    bitacora("bo: la catedra recomienda ampliar el rango de busqueda en esos hiperparametros")
  } else bitacora(paste0("bo: ninguno del top ", config$wf$top_prod, " esta a menos del ",
                         100 * config$bayesiana$aviso_borde, " % de un borde"))
  writeLines(if (length(avisos)) avisos else "sin avisos", "BO_bordes.txt")
  subir_archivos(c("BO_top.txt", "BO_bordes.txt", ARCH_BITACORA))
}

# =========================================================================
# ETAPA wf: chequeo walk-forward
# =========================================================================
#
# El top 10 de la bayesiana se entrena en los 3 folds, con las ksemillerio
# primeras semillas de la bayesiana (las mismas para todos; con
# ksemillerio = 1, una sola). La bayesiana miro solo
# 202104: 202105 y 202106 son meses que no vio. Se eligen los 5 con mejor
# ganancia promedio en los 3 folds. Cada (configuracion, fold) se guarda en
# wf/ apenas termina: reanudable y repartible entre VMs (DMEYF_PARTE).

etapa_wf <- function() {
  log <- leer_bo_log()
  if (nrow(log) < N_EVALS && BUCKET != "") {
    gcloud(c("storage", "cp", paste0(GS_EXP, "/", ARCH_BO_LOG), ARCH_BO_LOG))
    log <- leer_bo_log()
  }
  if (nrow(log) < N_EVALS) stop("La bayesiana no termino: BO_log.txt tiene ", nrow(log), " de ",
                                N_EVALS, " evaluaciones", call. = FALSE)
  post_bo()
  top <- fread("BO_top.txt", sep = "\t")
  # las ksemillerio primeras semillas de la bayesiana (con ksemillerio = 1, una
  # sola); con arboles chicos (wf-epic) una semilla sola no mide nada
  semillas_wf <- sortear_primos(config$bayesiana$kmaldicion * config$bayesiana$ksemillerio)[
    seq_len(config$bayesiana$ksemillerio)]
  semilla_wf <- paste(semillas_wf, collapse = ";")

  dir.create("wf", showWarnings = FALSE)
  trabajos <- CJ(fold = seq_along(FOLDS), rank_bo = top$rank_bo)   # ordenados por fold
  trabajos[, archivo := sprintf("wf/wf_fold%d_top%02d.txt", fold, rank_bo)]
  mios <- trabajos[mi_parte(.N)]
  pendientes <- mios[!file.exists(archivo)]
  bitacora(paste0("wf: ", nrow(trabajos), " entrenamientos en total, ", nrow(mios), " de esta parte (",
                  PARTE_TXT, "), ", nrow(pendientes), " pendientes | semilla ", semilla_wf))

  for (k in unique(pendientes$fold)) {
    part <- FOLDS[[k]]
    datos <- armar_particion_datos(part)
    for (r in pendientes[fold == k, rank_bo]) {
      t0 <- Sys.time()
      fila <- top[rank_bo == r]
      hp <- hp_de_fila(fila)
      prob <- 0
      for (s in semillas_wf) prob <- prob + entrenar_y_predecir(hp, s, datos)$prob
      g <- ganancia_suave(prob, datos$clase_test)
      res <- data.table(rank_bo = r, iter_bo = fila$iter, fold = k, mes_test = part$test,
                        entrena = paste0(min(part$train), "-", max(part$train)),
                        as.data.table(hp), metrica_bo = fila$metrica,
                        ganancia = g$ganancia, envios = g$envios, ganancia_cruda = g$ganancia_cruda,
                        semilla = semilla_wf, minutos = round(minutos(t0), 3))
      fwrite_atomico(res, sprintf("wf/wf_fold%d_top%02d.txt", k, r), sep = "\t")
      bitacora(sprintf("wf: fold %d (test %d) top %d: ganancia %.3f M en %d envios | %.1f min",
                       k, part$test, r, g$ganancia, g$envios, minutos(t0)))
      subir_checkpoints()
      subir_archivos(ARCH_BITACORA)
    }
    rm(datos); gc(full = TRUE, verbose = FALSE)
  }
  liberar_cache()
  juntar_wf(trabajos)
}

juntar_wf <- function(trabajos) {
  faltan <- trabajos[!file.exists(archivo)]
  if (nrow(faltan) > 0) {
    bitacora(paste0("wf: faltan ", nrow(faltan), " de ", nrow(trabajos),
                    " entrenamientos (de otras partes); WF_log.txt se arma cuando esten todos"))
    return(invisible(FALSE))
  }
  wf <- rbindlist(lapply(trabajos$archivo, fread, sep = "\t"))
  setorder(wf, fold, rank_bo)
  fwrite_atomico(wf, ARCH_WF_LOG, sep = "\t")

  # reporte: una fila por configuracion, ganancia y envios por fold, promedio
  wf[, columna := paste0("f", fold, "_", mes_test)]
  ancho <- dcast(wf, rank_bo + iter_bo + metrica_bo ~ columna, value.var = c("ganancia", "envios"))
  cols_gan <- grep("^ganancia_", names(ancho), value = TRUE)
  ancho[, ganancia_promedio := rowMeans(.SD), .SDcols = cols_gan]
  # promedio sin el fold de la bayesiana: los meses que la bayesiana no vio
  cols_no_vistos <- grep(paste0("^ganancia_f", config$meses$fold_bo, "_"), cols_gan, value = TRUE, invert = TRUE)
  ancho[, ganancia_promedio_no_vistos := rowMeans(.SD), .SDcols = cols_no_vistos]
  ancho <- merge(ancho, unique(wf[, c("rank_bo", HP_NOMBRES), with = FALSE]), by = "rank_bo")
  setorder(ancho, -ganancia_promedio, rank_bo)
  ancho[, rank_wf := .I]
  ancho[, elegido := rank_wf <= config$wf$top_prod]
  setcolorder(ancho, c("rank_wf", "elegido", "rank_bo", "iter_bo", HP_NOMBRES, "metrica_bo",
                       "ganancia_promedio", "ganancia_promedio_no_vistos"))
  fwrite_atomico(ancho, "WF_reporte.txt", sep = "\t")
  fwrite_atomico(ancho[elegido == TRUE], ARCH_ELEGIDOS, sep = "\t")

  cat("\n===== Chequeo walk-forward (ganancia suavizada en millones) =====\n")
  cat("Referencia del baseline: ~490-495 M en 202106 y ~565 M en 202104\n")
  print(ancho[, c("rank_wf", "elegido", "rank_bo", cols_gan, "ganancia_promedio",
                  "ganancia_promedio_no_vistos", grep("^envios_", names(ancho), value = TRUE)), with = FALSE])
  bitacora(sprintf("wf: elegidos (puesto en la BO) %s | ganancia promedio de los elegidos %.3f M (estimacion del desempeno)",
                   paste(ancho[elegido == TRUE, rank_bo], collapse = ", "),
                   ancho[elegido == TRUE, mean(ganancia_promedio)]))
  subir_archivos(c(ARCH_WF_LOG, "WF_reporte.txt", ARCH_ELEGIDOS, ARCH_BITACORA))
  invisible(TRUE)
}

# =========================================================================
# ETAPA prod
# =========================================================================
#
# 5 elegidos x 10 semillas = 50 modelos, un unico undersampling (el mismo
# azar), entre semillas cambia solo la semilla de LightGBM. Entrena
# 201907-202106 (la misma ventana de 24 meses), gap 202107, predice 202108.
# Ensamble = promedio de probabilidades. Cada modelo se guarda en pred/.

etapa_prod <- function() {
  if (!file.exists(ARCH_ELEGIDOS)) stop("No esta ", ARCH_ELEGIDOS, ": el walk-forward no termino", call. = FALSE)
  elegidos <- fread(ARCH_ELEGIDOS, sep = "\t")
  semillas <- sortear_primos(config$produccion$semillas)
  bitacora(paste0("prod: semillas ", paste(semillas, collapse = ", ")))

  dir.create("pred", showWarnings = FALSE)
  trabajos <- CJ(top = seq_len(nrow(elegidos)), s = seq_along(semillas))
  trabajos[, semilla := semillas[s]]
  trabajos[, archivo := sprintf("pred/pred_top%d_s%d.rds", top, semilla)]
  mios <- trabajos[mi_parte(.N)]
  pendientes <- mios[!file.exists(archivo)]
  bitacora(paste0("prod: ", nrow(trabajos), " modelos en total, ", nrow(mios), " de esta parte (",
                  PARTE_TXT, "), ", nrow(pendientes), " pendientes"))

  if (nrow(pendientes) > 0) {
    datos <- armar_particion_datos(PROD)
    liberar_cache()
    for (i in seq_len(nrow(pendientes))) {
      t0 <- Sys.time()
      tr <- pendientes[i]
      hp <- hp_de_fila(elegidos[tr$top])
      res <- entrenar_y_predecir(hp, tr$semilla, datos)
      # importancia de variables del primer modelo
      if (tr$top == 1 && tr$s == 1) {
        imp <- importancia_lgbm(res$modelo, "modelo_tmp.txt")
        fwrite_atomico(imp, sprintf("importancia_top1_s%d.txt", tr$semilla), sep = "\t")
      }
      saveRDS_atomico(data.table(numero_de_cliente = datos$cliente_test, prob = res$prob), tr$archivo)
      rm(res); gc(verbose = FALSE)
      bitacora(sprintf("prod: top %d (puesto %d en la BO) semilla %d lista en %.1f min",
                       tr$top, elegidos$rank_bo[tr$top], tr$semilla, minutos(t0)))
      subir_checkpoints()
      subir_archivos(ARCH_BITACORA)
    }
    rm(datos); gc(full = TRUE, verbose = FALSE)
  }
  juntar_prod(trabajos, elegidos)
}

juntar_prod <- function(trabajos, elegidos) {
  faltan <- trabajos[!file.exists(archivo)]
  if (nrow(faltan) > 0) {
    bitacora(paste0("prod: faltan ", nrow(faltan), " de ", nrow(trabajos),
                    " modelos (de otras partes); la entrega se arma cuando esten todos"))
    return(invisible(FALSE))
  }
  preds <- lapply(trabajos$archivo, readRDS)
  for (p in preds[-1]) if (!identical(p$numero_de_cliente, preds[[1]]$numero_de_cliente)) {
    stop("prod: las predicciones no son de los mismos clientes")
  }
  pred <- data.table(numero_de_cliente = preds[[1]]$numero_de_cliente,
                     prob = Reduce(`+`, lapply(preds, `[[`, "prob")) / length(preds))
  generar_entregas(pred, PATH_EXP, ENVIOS, CORTES)
  bitacora(sprintf("prod: ensamble de %d modelos (%d configuraciones x %d semillas) | %d clientes de %d | corte %d | ganancia esperada (promedio walk-forward de los elegidos) %.3f M",
                   length(preds), nrow(elegidos), length(preds) / nrow(elegidos), nrow(pred),
                   PROD$test, ENVIOS, mean(elegidos$ganancia_promedio)))
  subir_checkpoints()
  subir_archivos(c("prediccion_202108.csv", ARCH_BITACORA))
  if (BUCKET != "") gcloud(c("storage", "rsync", "--recursive", shQuote(file.path(PATH_EXP, "entregas")),
                             paste0(GS_EXP, "/entregas")))
  invisible(TRUE)
}

# importancia de variables (Gain, Cover, Frequency) igual a lgb.importance,
# pero leyendo el modelo guardado en disco de a pedazos (de lightgbm_bo.R):
# lgb.importance arma todo el modelo como un unico JSON en memoria, y con
# miles de arboles de miles de hojas supera el limite de 2^31-1 bytes de un
# string de R
importancia_lgbm <- function(modelo, archivo) {
  lgb.save(modelo, archivo)
  on.exit(unlink(archivo))
  con <- file(archivo, "r")
  on.exit(close(con), add = TRUE)
  nombres <- NULL
  feat <- list(); gain <- list(); cover <- list(); k <- 0L
  repeat {
    lineas <- readLines(con, n = 20000L)
    if (length(lineas) == 0L) break
    if (is.null(nombres)) {
      fn <- grep("^feature_names=", lineas, value = TRUE)
      if (length(fn)) nombres <- strsplit(sub("^feature_names=", "", fn[1]), " ")[[1]]
    }
    sf <- grep("^split_feature=", lineas, value = TRUE)
    sg <- grep("^split_gain=", lineas, value = TRUE)
    ic <- grep("^internal_count=", lineas, value = TRUE)
    for (j in seq_along(sf)) {
      k <- k + 1L
      feat[[k]] <- as.integer(strsplit(sub("^split_feature=", "", sf[j]), " ")[[1]])
      gain[[k]] <- as.numeric(strsplit(sub("^split_gain=", "", sg[j]), " ")[[1]])
      cover[[k]] <- as.numeric(strsplit(sub("^internal_count=", "", ic[j]), " ")[[1]])
    }
  }
  dt <- data.table(Feature = nombres[unlist(feat) + 1L], g = unlist(gain), c = unlist(cover))
  imp <- dt[, list(Gain = sum(g), Cover = sum(c), Frequency = .N), by = Feature]
  imp[, `:=`(Gain = Gain / sum(Gain), Cover = Cover / sum(Cover), Frequency = Frequency / sum(Frequency))]
  setorder(imp, -Gain)
  imp[]
}

# =========================================================================
# ETAPA wfpred
# =========================================================================
#
# El wf guarda solo la ganancia. Para medir ensambles entre corridas en los
# meses con clase (202104-202106) hacen falta las probabilidades: se
# reentrenan los mejores del walk-forward, igual que en el wf (mismas
# semillas, mismo promedio), y se guarda una rds por (fold, configuracion)
# con numero_de_cliente, prob y clase_ternaria. La ganancia se compara con
# WF_log.txt como control de que el modelo es el mismo.

etapa_wfpred <- function() {
  if (!file.exists(ARCH_ELEGIDOS)) stop("No esta ", ARCH_ELEGIDOS, ": el walk-forward no termino", call. = FALSE)
  elegidos <- fread(ARCH_ELEGIDOS, sep = "\t")
  n_top <- min(as.integer(Sys.getenv("DMEYF_WFPRED_TOP", "1")), nrow(elegidos))
  # con hiperparametros reusados de otra corrida (sin wf propio) no hay WF_log.txt
  wf_log <- if (file.exists(ARCH_WF_LOG)) fread(ARCH_WF_LOG, sep = "\t") else data.table(fold = integer(0), rank_bo = integer(0), ganancia = numeric(0))
  semillas_wf <- sortear_primos(config$bayesiana$kmaldicion * config$bayesiana$ksemillerio)[
    seq_len(config$bayesiana$ksemillerio)]
  dir.create("wfpred", showWarnings = FALSE)
  trabajos <- CJ(fold = seq_along(FOLDS), top = seq_len(n_top))
  trabajos[, archivo := sprintf("wfpred/wfpred_fold%d_top%d.rds", fold, top)]
  pendientes <- trabajos[!file.exists(archivo)]
  bitacora(paste0("wfpred: ", nrow(trabajos), " entrenamientos, ", nrow(pendientes), " pendientes | ",
                  length(semillas_wf), " semilla(s) por modelo"))
  for (k in unique(pendientes$fold)) {
    datos <- armar_particion_datos(FOLDS[[k]])
    for (t in pendientes[fold == k, top]) {
      t0 <- Sys.time()
      hp <- hp_de_fila(elegidos[t])
      prob <- 0
      for (sm in semillas_wf) prob <- prob + entrenar_y_predecir(hp, sm, datos)$prob
      prob <- prob / length(semillas_wf)
      g <- ganancia_suave(prob, datos$clase_test)
      g_wf <- wf_log[fold == k & rank_bo == elegidos$rank_bo[t], ganancia]
      if (length(g_wf) != 1) g_wf <- NA_real_
      saveRDS_atomico(data.table(numero_de_cliente = datos$cliente_test, prob = prob,
                                 clase_ternaria = datos$clase_test),
                      sprintf("wfpred/wfpred_fold%d_top%d.rds", k, t))
      bitacora(sprintf("wfpred: fold %d (test %d) top %d (puesto %d en la BO): ganancia %.3f M (en el wf %.3f M) | %.1f min",
                       k, FOLDS[[k]]$test, t, elegidos$rank_bo[t], g$ganancia, g_wf, minutos(t0)))
      subir_checkpoints()
      subir_archivos(ARCH_BITACORA)
    }
    rm(datos); gc(full = TRUE, verbose = FALSE)
  }
  liberar_cache()
}

# =========================================================================
# Ejecucion
# =========================================================================

t_inicio <- Sys.time()
if (ETAPA %in% c("datos", "todo")) invisible(etapa_datos())
if (ETAPA %in% c("bo", "todo")) invisible(etapa_bo())
if (ETAPA %in% c("wf", "todo")) invisible(etapa_wf())
if (ETAPA %in% c("prod", "todo")) invisible(etapa_prod())
if (ETAPA == "wfpred") invisible(etapa_wfpred())
bitacora(paste0("Fin etapa ", ETAPA, " en ", round(minutos(t_inicio), 1), " min"))
subir_archivos(c(ARCH_BITACORA, ARCH_COMMIT, ARCH_CONFIG_USADA, "baseline_mejorado.yaml", "particiones.txt"))
