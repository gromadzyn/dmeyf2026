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
  p <- fread(f)[, list(numero_de_cliente, prob)]
  setorder(p, numero_de_cliente)
  p
})

# todas tienen que tener los mismos clientes de 202108
for (i in seq_along(preds)[-1]) {
  if (!identical(preds[[i]]$numero_de_cliente, preds[[1]]$numero_de_cliente)) {
    stop("Las predicciones de ", carpetas[1], " y ", carpetas[i], " no son de los mismos clientes")
  }
}

# promedio de probabilidades, como dentro de cada corrida (Laura: rindio
# mas que promediar rankings)
pred <- data.table(numero_de_cliente = preds[[1]]$numero_de_cliente,
                   prob = Reduce(`+`, lapply(preds, `[[`, "prob")) / length(preds))

# cuanto se parecen las corridas: coincidencia de los primeros ENVIOS
top <- lapply(preds, function(p) p[order(-prob, numero_de_cliente)][seq_len(min(ENVIOS, .N)), numero_de_cliente])
cat("Coincidencia de los primeros", ENVIOS, "entre corridas:\n")
for (i in seq_along(top)) for (j in seq_along(top)) if (i < j) {
  cat(sprintf("  %s vs %s: %.1f %%\n", basename(carpetas[i]), basename(carpetas[j]),
              100 * length(intersect(top[[i]], top[[j]])) / length(top[[i]])))
}

generar_entregas(pred, SALIDA, ENVIOS, CORTES)
writeLines(carpetas, file.path(SALIDA, "carpetas_ensambladas.txt"))
cat("Ensamble de", length(carpetas), "primigenias en", SALIDA, "\n")
