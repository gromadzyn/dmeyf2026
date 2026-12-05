# Archivos de entrega para 202108. Lo usan baseline_mejorado.R y
# ensamblar_primigenias.R, asi los dos generan exactamente el mismo formato.
#
# pred: data.table con numero_de_cliente y prob (una fila por cliente de 202108)
# Genera en `carpeta`:
#   prediccion_202108.csv            numero_de_cliente, prob, posicion
#   entregas/K<N>.csv                los numero_de_cliente de los primeros N (un archivo por corte)
#   entregas/entrega_<envios>_Predicted.csv   numero_de_cliente, Predicted (0/1) al corte elegido
# El formato exacto de la entrega no esta confirmado: por eso se generan los dos.

generar_entregas <- function(pred, carpeta, envios, cortes) {
  pred <- copy(pred[, list(numero_de_cliente, prob)])
  if (anyDuplicated(pred$numero_de_cliente)) stop("hay clientes repetidos en la prediccion")
  if (anyNA(pred$prob)) stop("hay probabilidades NA en la prediccion")

  # mayor probabilidad primero; ante empates, el numero_de_cliente menor
  # (asi el orden no depende del orden de las filas: reproducible)
  setorder(pred, -prob, numero_de_cliente)
  pred[, posicion := seq_len(.N)]

  dir.create(file.path(carpeta, "entregas"), showWarnings = FALSE, recursive = TRUE)
  escribir <- function(x, archivo) {
    tmp <- paste0(archivo, ".tmp")
    fwrite(x, tmp)
    file.rename(tmp, archivo)
  }
  escribir(pred, file.path(carpeta, "prediccion_202108.csv"))

  for (n in sort(unique(c(cortes, envios)))) {
    if (n > nrow(pred)) cat("ATENCION: corte", n, "mayor que la cantidad de clientes (", nrow(pred), ")\n")
    escribir(pred[seq_len(min(n, .N)), list(numero_de_cliente)],
             file.path(carpeta, "entregas", paste0("K", n, ".csv")))
  }

  escribir(pred[, list(numero_de_cliente, Predicted = as.integer(posicion <= envios))],
           file.path(carpeta, "entregas", paste0("entrega_", envios, "_Predicted.csv")))

  cat("Entregas en ", file.path(carpeta, "entregas"), ": cortes ",
      paste(sort(unique(c(cortes, envios))), collapse = ", "),
      " | Predicted = 1 en los primeros ", envios, "\n", sep = "")
  invisible(pred)
}
