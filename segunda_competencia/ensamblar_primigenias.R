# Ensamble de semillas primigenias (segunda competencia DMEyF 2026)
#
# Promedia las probabilidades de prediccion_202108.csv de varias corridas de
# baseline_mejorado.R con distintas primigenias (cada una en su carpeta,
# ej. exp/bm_170383, exp/bm_<otra>) y genera los mismos archivos de entrega.
# Ensamblar primigenias dio +4 a +10 M en el experimento de seleccion de meses.
#
# Uso:
#   Rscript segunda_competencia/ensamblar_primigenias.R exp/bm_170383 exp/bm_xxxxxx [exp/bm_yyyyyy ...]
# Variables de entorno:
#   DMEYF_ENVIOS  corte de la entrega (por defecto 11000)
#   DMEYF_SALIDA  carpeta de salida (por defecto exp/ensamble_primigenias)
#   DMEYF_HOME    carpeta base para las rutas relativas (por defecto ~/dmeyf)
#   DMEYF_PROMEDIO  prob (por defecto) o rank. Con corridas de distinta familia
#                 (bm y epic) usar rank: sus probabilidades estan en escalas muy
#                 distintas (en el puesto 11000, bm 0,0008 y epic 0,26) y el
#                 promedio de probabilidades queda 99,4 % igual al ranking de epic
#   DMEYF_PESOS   pesos por carpeta, en el mismo orden, ej. "1,1,1,3" (por defecto
#                 todos iguales; se normalizan para sumar 1)

suppressPackageStartupMessages({
  library(data.table)
  library(yaml)
})

args_r <- commandArgs(trailingOnly = FALSE)
archivo_script <- sub("^--file=", "", grep("^--file=", args_r, value = TRUE))
DIR_SCRIPT <- if (length(archivo_script) == 1) dirname(normalizePath(archivo_script)) else getwd()
source(file.path(DIR_SCRIPT, "entregas.R"))

HOME_DMEYF <- path.expand(Sys.getenv("DMEYF_HOME", "~/dmeyf"))
ruta <- function(x) if (grepl("^(/|~)", x)) path.expand(x) else file.path(HOME_DMEYF, x)

carpetas <- commandArgs(trailingOnly = TRUE)
if (length(carpetas) < 2) stop("Uso: Rscript ensamblar_primigenias.R <carpeta1> <carpeta2> [...]")
carpetas <- sapply(carpetas, ruta)

config <- read_yaml(file.path(DIR_SCRIPT, "baseline_mejorado.yaml"))
ENVIOS <- as.integer(Sys.getenv("DMEYF_ENVIOS", config$produccion$envios))
CORTES <- with(config$produccion$cortes, seq(desde, hasta, by = paso))
SALIDA <- ruta(Sys.getenv("DMEYF_SALIDA", "exp/ensamble_primigenias"))
dir.create(SALIDA, showWarnings = FALSE, recursive = TRUE)

preds <- lapply(carpetas, function(d) {
  f <- file.path(d, "prediccion_202108.csv")
  if (!file.exists(f)) stop("No esta ", f, ": esa corrida no termino produccion")
  p <- fread(f)[, list(numero_de_cliente = as.numeric(numero_de_cliente), prob)]   # el csv puede leerse como int o double
  setorder(p, numero_de_cliente)
  p
})

# todas tienen que tener los mismos clientes de 202108
for (i in seq_along(preds)[-1]) {
  if (!identical(preds[[i]]$numero_de_cliente, preds[[1]]$numero_de_cliente)) {
    stop("Las predicciones de ", carpetas[1], " y ", carpetas[i], " no son de los mismos clientes")
  }
}

PROMEDIO <- Sys.getenv("DMEYF_PROMEDIO", "prob")
if (!PROMEDIO %in% c("prob", "rank")) stop("DMEYF_PROMEDIO tiene que ser prob o rank")
pesos_txt <- Sys.getenv("DMEYF_PESOS", "")
pesos <- if (pesos_txt == "") rep(1, length(preds)) else as.numeric(strsplit(pesos_txt, ",", fixed = TRUE)[[1]])
if (length(pesos) != length(preds) || anyNA(pesos) || any(pesos < 0) || sum(pesos) == 0) {
  stop("DMEYF_PESOS tiene que tener un peso >= 0 por carpeta (", length(preds), ")")
}
pesos <- pesos / sum(pesos)

# prob: promedio de probabilidades, como dentro de cada corrida (Laura: rindio
# mas que promediar rankings entre modelos de la misma familia).
# rank: cada corrida pasa a percentil (1 = la mayor probabilidad) y se
# promedian los percentiles; la columna prob de la salida es ese puntaje.
puntaje <- function(p) if (PROMEDIO == "rank") frank(p, ties.method = "average") / length(p) else p
pred <- data.table(numero_de_cliente = preds[[1]]$numero_de_cliente,
                   prob = Reduce(`+`, Map(function(p, w) w * puntaje(p$prob), preds, pesos)))
cat("Promedio de ", PROMEDIO, " con pesos ", paste(sprintf("%s=%.3f", basename(carpetas), pesos), collapse = ", "), "\n", sep = "")

# cuanto se parecen las corridas: coincidencia de los primeros ENVIOS
top <- lapply(preds, function(p) p[order(-prob, numero_de_cliente)][seq_len(min(ENVIOS, .N)), numero_de_cliente])
cat("Coincidencia de los primeros", ENVIOS, "entre corridas:\n")
for (i in seq_along(top)) for (j in seq_along(top)) if (i < j) {
  cat(sprintf("  %s vs %s: %.1f %%\n", basename(carpetas[i]), basename(carpetas[j]),
              100 * length(intersect(top[[i]], top[[j]])) / length(top[[i]])))
}

top_ens <- pred[order(-prob, numero_de_cliente)][seq_len(min(ENVIOS, .N)), numero_de_cliente]
cat("Coincidencia del ensamble con cada corrida (primeros ", ENVIOS, "):\n", sep = "")
for (i in seq_along(top)) cat(sprintf("  %s: %.1f %%\n", basename(carpetas[i]),
                                      100 * length(intersect(top_ens, top[[i]])) / length(top_ens)))

generar_entregas(pred, SALIDA, ENVIOS, CORTES)
writeLines(paste0(carpetas, "\t", PROMEDIO, "\t", pesos), file.path(SALIDA, "carpetas_ensambladas.txt"))
cat("Ensamble de", length(carpetas), "corridas en", SALIDA, "\n")
