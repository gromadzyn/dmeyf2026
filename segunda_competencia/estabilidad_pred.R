# Estabilidad de la prediccion de produccion frente a las semillas (no necesita clases).
#   Rscript segunda_competencia/estabilidad_pred.R <carpeta_exp> [<carpeta_exp> ...]
# Lee pred/*.rds de cada carpeta y escribe en ella:
#   estab_uno.txt      solape de los primeros K clientes de cada modelo con el ensamble completo
#   estab_mitades.txt  solape entre dos ensambles armados con mitades disjuntas de las semillas
#                      (100 particiones al azar, estratificadas por configuracion)
#   estab_configs.txt  solape entre los ensambles de cada configuracion (si hay mas de una)
suppressMessages(library(data.table))
K <- 11000
top <- function(p, ids) ids[order(-p)][1:K]
sol <- function(a, b) length(intersect(a, b)) / K
for (e in commandArgs(trailingOnly = TRUE)) {
  set.seed(170383)
  arch <- list.files(file.path(e, "pred"), pattern = "\\.rds$", full.names = TRUE)
  ps <- lapply(arch, readRDS)
  ids <- ps[[1]]$numero_de_cliente
  for (p in ps[-1]) stopifnot(identical(p$numero_de_cliente, ids))
  M <- sapply(ps, `[[`, "prob")
  config <- sub("pred_(top\\d+)_s.*", "\\1", basename(arch))
  full <- top(rowMeans(M), ids)
  uno <- sapply(seq_len(ncol(M)), function(j) sol(top(M[, j], ids), full))
  mit <- replicate(100, {
    a <- unlist(lapply(split(seq_along(config), config), function(ix) sample(ix, floor(length(ix) / 2))))
    b <- setdiff(seq_along(config), a)
    sol(top(rowMeans(M[, a, drop = FALSE]), ids), top(rowMeans(M[, b, drop = FALSE]), ids))
  })
  fwrite(data.table(modelo = basename(arch), solape_con_ensamble = uno), file.path(e, "estab_uno.txt"), sep = "\t")
  fwrite(data.table(solape_mitades = mit, modelos_por_mitad = floor(ncol(M) / 2)),
         file.path(e, "estab_mitades.txt"), sep = "\t")
  if (uniqueN(config) > 1) {
    tops <- lapply(split(seq_along(config), config), function(ix) top(rowMeans(M[, ix, drop = FALSE]), ids))
    cc <- combn(names(tops), 2)
    fwrite(data.table(a = cc[1, ], b = cc[2, ], solape = apply(cc, 2, function(x) sol(tops[[x[1]]], tops[[x[2]]]))),
           file.path(e, "estab_configs.txt"), sep = "\t")
  }
  cat(e, ": 1 modelo vs ensamble", round(mean(uno), 4), "| mitades", round(mean(mit), 4), "\n")
}
