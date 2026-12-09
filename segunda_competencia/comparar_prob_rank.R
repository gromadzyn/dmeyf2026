# Compara dos maneras de promediar el ensamble final (epic 0,5 / bm 0,5, iguales
# dentro de cada familia):
#   rank: promedio de percentiles (lo que se entrego)
#   prob: promedio de probabilidades, como sugiere la catedra
# Para cada una: ganancia en 202106 y 202105 (no vistos) y 202104 cortando en
# 9000..14000 envios, y el corte optimo del ensamble mismo (el "nuevo animal").
# Despues: cuanto cambia la lista de 202108 si se usa prob en vez de rank.
#
# Uso: DMEYF_HOME=/home/guido/dmeyf_eval Rscript comparar_prob_rank.R
suppressMessages({ library(data.table); library(yaml) })
DIR_SCRIPT <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))))
config <- read_yaml(file.path(DIR_SCRIPT, "baseline_mejorado.yaml"))
H <- path.expand(Sys.getenv("DMEYF_HOME", "/home/guido/dmeyf_eval"))
CORRIDAS <- c("bm_170383", "bm_423823", "bm_172877", "bm_314159",
              "epic_170383", "epic_172877", "epic_314159", "epic_999983", "epic_423823")
familia <- sub("_[0-9]+$", "", CORRIDAS)
peso <- ifelse(familia == "bm", 0.5 / sum(familia == "bm"), 0.5 / sum(familia == "epic"))
MESES <- c("1" = 202106L, "2" = 202105L, "3" = 202104L)
CORTES <- seq(9000L, 14000L, by = 500L)
percentil <- function(p) frank(p, ties.method = "average") / length(p)
puntaje <- function(m, metodo) {
  Reduce(`+`, lapply(seq_along(CORRIDAS), function(i) {
    p <- m[[CORRIDAS[i]]]
    peso[i] * if (metodo == "rank") percentil(p) else p
  }))
}

res <- rbindlist(lapply(names(MESES), function(k) {
  m <- Reduce(function(a, b) merge(a, b, by = c("numero_de_cliente", "clase_ternaria")), lapply(CORRIDAS, function(r) {
    p <- readRDS(file.path(H, "exp", r, "wfpred", sprintf("wfpred_fold%s_top1.rds", k)))
    p <- p[, list(numero_de_cliente = as.numeric(numero_de_cliente), clase_ternaria, prob)]
    setnames(p, "prob", r)
  }))
  gan <- ifelse(m$clase_ternaria == "BAJA+2", config$ganancia$acierto, config$ganancia$error) / 1e6
  rbindlist(lapply(c("rank", "prob"), function(metodo) {
    acum <- cumsum(gan[order(-puntaje(m, metodo))])
    suave <- frollmean(acum, n = config$bayesiana$ventana_suavizado, align = "center", na.rm = TRUE)
    data.table(metodo, mes = MESES[[k]], corte = CORTES, ganancia = acum[CORTES],
               max_suave = max(suave, na.rm = TRUE), corte_optimo_suave = which.max(suave))
  }))
}))

cat("== Ganancia (M) segun el corte, promedio de 202106 y 202105 ==\n")
print(dcast(res[mes != 202104L, list(g = round(mean(ganancia), 1)), by = list(metodo, corte)], metodo ~ corte, value.var = "g"))
cat("\n== Por mes, cortando en 11000, y corte optimo del ensamble (maximo suavizado) ==\n")
print(res[corte == 11000L, list(metodo, mes, g_11000 = round(ganancia, 1), max_suave = round(max_suave, 1), corte_optimo_suave)])

# 202108: que cambia en la lista
prod <- Reduce(function(a, b) merge(a, b, by = "numero_de_cliente"), lapply(CORRIDAS, function(r) {
  p <- fread(file.path(H, "prod", r, "prediccion_202108.csv"), select = c("numero_de_cliente", "prob"))
  setnames(p, "prob", r)
}))
top_r <- prod$numero_de_cliente[order(-puntaje(prod, "rank"))][1:11000]
top_p <- prod$numero_de_cliente[order(-puntaje(prod, "prob"))][1:11000]
cat(sprintf("\n202108: los primeros 11000 de prob y de rank comparten %.1f %% de los clientes\n",
            100 * mean(top_p %in% top_r)))
