# Grilla de pesos para el ensamble final (segunda competencia DMEyF 2026)
#
# Con las predicciones de los folds (etapa wfpred) de varias corridas, agrupa
# las corridas por familia (el nombre de la carpeta sin la primigenia: bm,
# epic, epicbase), promedia rankings dentro de cada familia con pesos iguales
# y prueba todas las combinaciones de pesos entre familias con paso
# DMEYF_PASO (0.1). Para cada combinacion mide, en cada mes con clase:
#   - la ganancia exacta cortando en 9000, 9500, ..., 13000 envios
#   - la ganancia maxima suavizada (la del walk-forward)
# y resume en los meses que la bayesiana no vio (202106 y 202105): promedio y
# peor mes. 202104 se informa pero no se usa para elegir.
#
# Uso:
#   Rscript segunda_competencia/evaluar_pesos.R exp/bm_170383 exp/bm_423823 exp/epic_170383 [...]
# Deja en el directorio actual: pesos_detalle.txt (todo) y pesos_resumen.txt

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
nombres <- basename(carpetas)
familia <- sub("_[0-9]+$", "", nombres)
FAMILIAS <- unique(familia)
PASO <- as.numeric(Sys.getenv("DMEYF_PASO", "0.1"))
TOP <- as.integer(Sys.getenv("DMEYF_TOP", "1"))
CORTES <- seq(9000L, 13000L, by = 500L)
ACIERTO <- config$ganancia$acierto
ERROR <- config$ganancia$error
VENTANA <- config$bayesiana$ventana_suavizado
MESES <- c("1" = 202106L, "2" = 202105L, "3" = 202104L)
NO_VISTOS <- c(202106L, 202105L)

cat("Familias:\n")
for (f in FAMILIAS) cat("  ", f, ": ", paste(nombres[familia == f], collapse = ", "), "\n", sep = "")

# todas las combinaciones de pesos por familia que suman 1, con paso PASO
n_pasos <- round(1 / PASO)
grilla <- as.data.table(expand.grid(rep(list(0:n_pasos), length(FAMILIAS))))
grilla <- grilla[rowSums(grilla) == n_pasos] * PASO
setnames(grilla, paste0("w_", FAMILIAS))
cat(nrow(grilla), "combinaciones de pesos\n")

percentil <- function(p) frank(p, ties.method = "average") / length(p)

det <- rbindlist(lapply(names(MESES), function(k) {
  preds <- lapply(seq_along(carpetas), function(i) {
    f <- file.path(carpetas[i], "wfpred", sprintf("wfpred_fold%s_top%d.rds", k, TOP))
    if (!file.exists(f)) stop("No esta ", f)
    p <- readRDS(f)[, list(numero_de_cliente = as.numeric(numero_de_cliente), prob, clase_ternaria)]
    setnames(p, "prob", nombres[i])
    p
  })
  m <- Reduce(function(a, b) merge(a, b[, -"clase_ternaria"], by = "numero_de_cliente"), preds)
  if (nrow(m) != nrow(preds[[1]])) stop("fold ", k, ": las corridas no tienen los mismos clientes")
  gan <- ifelse(m$clase_ternaria == "BAJA+2", ACIERTO, ERROR) / 1e6
  # puntaje de cada familia: promedio de percentiles de sus corridas
  fam <- sapply(FAMILIAS, function(f) {
    ns <- nombres[familia == f]
    Reduce(`+`, lapply(ns, function(n) percentil(m[[n]]))) / length(ns)
  })
  rbindlist(lapply(seq_len(nrow(grilla)), function(g) {
    w <- unlist(grilla[g])
    score <- as.vector(fam %*% w)
    acum <- cumsum(gan[order(-score)])
    suave <- frollmean(acum, n = VENTANA, align = "center", na.rm = TRUE)
    data.table(grilla[g], mes = MESES[[k]], corte = c(CORTES, NA_integer_),
               ganancia = c(acum[CORTES], max(suave, na.rm = TRUE)),
               medida = c(rep("corte", length(CORTES)), "suave"),
               envios_suave = which.max(suave))
  }))
}))
fwrite(det, "pesos_detalle.txt", sep = "\t")

cols_w <- paste0("w_", FAMILIAS)
nv <- det[mes %in% NO_VISTOS]
res <- nv[, list(prom_no_vistos = mean(ganancia), peor_mes = min(ganancia)), by = c(cols_w, "medida", "corte")]
res <- merge(res, det[mes == 202104L, c(cols_w, "medida", "corte", "ganancia"), with = FALSE][, list(g_202104 = ganancia), by = c(cols_w, "medida", "corte")],
             by = c(cols_w, "medida", "corte"))
fwrite(res, "pesos_resumen.txt", sep = "\t")

options(width = 250, datatable.print.class = FALSE)
r1 <- function(x) round(x, 1)

cat("\n== Cortando en 11000 envios: las 15 mejores combinaciones (promedio 202106 y 202105, M) ==\n")
t11 <- res[medida == "corte" & corte == 11000L][order(-prom_no_vistos)]
print(t11[1:min(15, .N), c(cols_w, "prom_no_vistos", "peor_mes", "g_202104"), with = FALSE][, lapply(.SD, function(x) if (is.numeric(x)) r1(x) else x)])

cat("\n== Cada familia sola y pesos iguales, cortando en 11000 ==\n")
esquinas <- t11[rowSums(t11[, cols_w, with = FALSE] == 1) == 1 |
                  apply(t11[, cols_w, with = FALSE], 1, function(w) all(abs(w - w[1]) < 0.051))]
print(esquinas[, c(cols_w, "prom_no_vistos", "peor_mes", "g_202104"), with = FALSE][, lapply(.SD, function(x) if (is.numeric(x)) r1(x) else x)])

cat("\n== Maxima suavizada: las 10 mejores ==\n")
ts <- res[medida == "suave"][order(-prom_no_vistos)]
print(ts[1:min(10, .N), c(cols_w, "prom_no_vistos", "peor_mes", "g_202104"), with = FALSE][, lapply(.SD, function(x) if (is.numeric(x)) r1(x) else x)])

# corte: para las 5 mejores de 11000, la ganancia promedio no vista segun el corte
cat("\n== Sensibilidad al corte (promedio no vistos), 5 mejores combinaciones a 11000 ==\n")
mejores <- t11[1:min(5, .N), cols_w, with = FALSE]
sens <- merge(res[medida == "corte"], mejores, by = cols_w)
print(dcast(sens, as.formula(paste(paste(cols_w, collapse = "+"), "~ corte")), value.var = "prom_no_vistos")[, lapply(.SD, r1)])
cat("\nGuardado en", getwd(), ": pesos_resumen.txt, pesos_detalle.txt\n")
