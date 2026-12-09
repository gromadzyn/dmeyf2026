# Ganancia por mes de cada corrida y de sus ensambles (segunda competencia DMEyF 2026)
#
# Usa las predicciones de los folds que guarda DMEYF_ETAPA=wfpred
# (exp/<carpeta>/wfpred/wfpred_fold<k>_top1.rds: numero_de_cliente, prob,
# clase_ternaria) y mide, en cada mes con clase (202106, 202105, 202104):
#   - cada corrida sola
#   - todos los subconjuntos de 2 o mas corridas, promedio de rankings con pesos iguales
#   - todas juntas con promedio de probabilidades (para comparar)
# Dos medidas: la ganancia suavizada maxima (la del walk-forward, en M) y la
# ganancia exacta enviando los primeros DMEYF_ENVIOS (11000), que es la entrega.
# Ojo: el fold 3 (202104) es el mes en el que se hizo la bayesiana: los que
# importan son 202106 y 202105.
#
# Uso:
#   Rscript segunda_competencia/evaluar_ensambles.R exp/epic_170383 exp/bm_170383 exp/bm_423823
# Variables: DMEYF_HOME (rutas relativas, ~/dmeyf), DMEYF_ENVIOS (11000), DMEYF_TOP (1)

suppressPackageStartupMessages({
  library(data.table)
  library(yaml)
})

args_r <- commandArgs(trailingOnly = FALSE)
archivo_script <- sub("^--file=", "", grep("^--file=", args_r, value = TRUE))
DIR_SCRIPT <- if (length(archivo_script) == 1) dirname(normalizePath(archivo_script)) else getwd()
config <- read_yaml(file.path(DIR_SCRIPT, "baseline_mejorado.yaml"))

HOME_DMEYF <- path.expand(Sys.getenv("DMEYF_HOME", "~/dmeyf"))
ruta <- function(x) if (grepl("^(/|~)", x)) path.expand(x) else file.path(HOME_DMEYF, x)
carpetas <- sapply(commandArgs(trailingOnly = TRUE), ruta)
if (length(carpetas) < 2) stop("Uso: Rscript evaluar_ensambles.R <carpeta1> <carpeta2> [...]")
nombres <- basename(carpetas)
ENVIOS <- as.integer(Sys.getenv("DMEYF_ENVIOS", config$produccion$envios))
TOP <- as.integer(Sys.getenv("DMEYF_TOP", "1"))
ACIERTO <- config$ganancia$acierto
ERROR <- config$ganancia$error
VENTANA <- config$bayesiana$ventana_suavizado
MESES <- c("1" = 202106L, "2" = 202105L, "3" = 202104L)

ganancias <- function(score, clase) {
  orden <- order(-score)
  gan <- ifelse(clase[orden] == "BAJA+2", ACIERTO, ERROR) / 1e6
  acum <- cumsum(gan)
  suave <- frollmean(acum, n = VENTANA, align = "center", na.rm = TRUE)
  c(suave = max(suave, na.rm = TRUE), envios_opt = which.max(suave),
    k_envios = acum[min(ENVIOS, length(acum))])
}

percentil <- function(p) frank(p, ties.method = "average") / length(p)

subconjuntos <- unlist(lapply(2:length(nombres), function(k) combn(seq_along(nombres), k, simplify = FALSE)),
                       recursive = FALSE)

res <- rbindlist(lapply(names(MESES), function(k) {
  preds <- lapply(seq_along(carpetas), function(i) {
    f <- file.path(carpetas[i], "wfpred", sprintf("wfpred_fold%s_top%d.rds", k, TOP))
    if (!file.exists(f)) stop("No esta ", f, ": correr antes DMEYF_ETAPA=wfpred en esa carpeta")
    p <- readRDS(f)[, list(numero_de_cliente = as.numeric(numero_de_cliente), prob, clase_ternaria)]
    setnames(p, "prob", nombres[i])
    p
  })
  m <- Reduce(function(a, b) merge(a, b[, -"clase_ternaria"], by = "numero_de_cliente"), preds)
  if (nrow(m) != nrow(preds[[1]])) stop("fold ", k, ": las corridas no tienen los mismos clientes")
  cat(sprintf("fold %s (%d): %d clientes, %d BAJA+2\n", k, MESES[[k]], nrow(m), sum(m$clase_ternaria == "BAJA+2")))

  filas <- list()
  for (i in seq_along(nombres)) {
    filas[[length(filas) + 1]] <- c(list(modelo = nombres[i], tipo = "sola"), as.list(ganancias(m[[nombres[i]]], m$clase_ternaria)))
  }
  for (s in subconjuntos) {
    score <- Reduce(`+`, lapply(nombres[s], function(n) percentil(m[[n]]))) / length(s)
    filas[[length(filas) + 1]] <- c(list(modelo = paste(nombres[s], collapse = " + "), tipo = "rank"),
                                    as.list(ganancias(score, m$clase_ternaria)))
  }
  score <- Reduce(`+`, lapply(nombres, function(n) m[[n]])) / length(nombres)
  filas[[length(filas) + 1]] <- c(list(modelo = paste(nombres, collapse = " + "), tipo = "prob"),
                                  as.list(ganancias(score, m$clase_ternaria)))
  out <- rbindlist(filas)
  out[, mes := MESES[[k]]]
  out
}))

ancho <- dcast(res, modelo + tipo ~ mes, value.var = c("suave", "k_envios"))
ancho[, suave_prom := rowMeans(.SD), .SDcols = patterns("^suave_")]
ancho[, suave_prom_no_vistos := rowMeans(.SD), .SDcols = c("suave_202105", "suave_202106")]
ancho[, k_prom_no_vistos := rowMeans(.SD), .SDcols = c("k_envios_202105", "k_envios_202106")]
setorder(ancho, -suave_prom_no_vistos)
num <- names(ancho)[sapply(ancho, is.numeric)]
ancho[, (num) := lapply(.SD, round, 1), .SDcols = num]

options(width = 250, datatable.print.class = FALSE)
cat("\nGanancia en M. suave = maxima suavizada (como el wf); k_envios = cortando en", ENVIOS,
    "\nno_vistos = 202105 y 202106 (la bayesiana miro 202104)\n\n")
print(ancho[, c("modelo", "tipo", "suave_202106", "suave_202105", "suave_202104", "suave_prom_no_vistos",
                "k_envios_202106", "k_envios_202105", "k_envios_202104", "k_prom_no_vistos"), with = FALSE])
fwrite(res, "evaluacion_ensambles_largo.txt", sep = "\t")
fwrite(ancho, "evaluacion_ensambles.txt", sep = "\t")
cat("\nGuardado en", getwd(), ": evaluacion_ensambles.txt (y _largo)\n")
