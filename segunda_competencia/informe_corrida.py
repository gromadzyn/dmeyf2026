"""Informe en PDF de una corrida de baseline_mejorado.R.

Lee la carpeta del experimento (o una copia bajada del bucket) y arma el PDF.

    uv run --no-project --with reportlab --with matplotlib --with pandas \
        python segunda_competencia/informe_corrida.py <carpeta_exp> <salida.pdf>

Usa solo archivos chicos: BO_log.txt, BO_top.txt, BO_bordes.txt, WF_*.txt,
bitacora_*.txt, particiones.txt, config_usada.yaml, datos/*.txt|yaml e
importancia_top1_*.txt (no hace falta bajar datos/dataset.fst ni pred/).
"""

import glob
import io
import os
import re
import sys
from datetime import datetime

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import pandas as pd
from reportlab.lib import colors
from reportlab.lib.enums import TA_LEFT
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import cm
from reportlab.platypus import (Image, KeepTogether, Paragraph,
                                SimpleDocTemplate, Spacer, Table, TableStyle)

EXP = sys.argv[1]
SALIDA = sys.argv[2]
NOMBRE = os.path.basename(os.path.normpath(EXP))

# paleta (reference palette del skill dataviz, modo claro)
AZUL, NARANJA, GRIS = "#257de0", "#f47230", "#9c9c9c"
TINTA, TINTA2 = "#191919", "#666666"


def ruta(*p):
    return os.path.join(EXP, *p)


def tsv(*p):
    return pd.read_csv(ruta(*p), sep="\t")


def fecha(s):
    return datetime.strptime(str(s), "%Y%m%d.%H%M%S")


def hm(minutos):
    h, m = divmod(int(round(minutos)), 60)
    return f"{h} h {m:02d} min" if h else f"{m} min"


# ---------------------------------------------------------------- datos
bo = tsv("BO_log.txt")
bo_top = tsv("BO_top.txt")
wf = tsv("WF_reporte.txt")
wf_log = tsv("WF_log.txt")
part = tsv("particiones.txt")
clase = tsv("datos", "clase_por_mes.txt")
bordes = open(ruta("BO_bordes.txt"), encoding="utf-8").read().strip().splitlines()
meta = dict(l.split(": ", 1) for l in open(ruta("datos", "meta.yaml")) if ": " in l)
verif = open(ruta("datos", "verificacion_media_hist.txt"), encoding="utf-8").read().strip().splitlines()
verif = list(dict.fromkeys(verif))  # la verificacion se escribio dos veces (2 arranques)

arch_bit = sorted(glob.glob(ruta("bitacora_*.txt")))
bit = pd.concat([pd.read_csv(a, sep="\t", dtype=str) for a in arch_bit], ignore_index=True)
bit["t"] = bit["fecha"].map(fecha)

arch_imp = sorted(glob.glob(ruta("importancia_top1_*.txt")))
imp = pd.read_csv(arch_imp[0], sep="\t") if arch_imp else None

cfg_txt = open(ruta("config_usada.yaml"), encoding="utf-8").read()


def cfg(clave, defecto="?"):
    m = re.search(rf"^\s*{clave}:\s*(.+)$", cfg_txt, re.M)
    return m.group(1).strip() if m else defecto


# producción: tiempos por modelo
prod = bit[bit["mensaje"].str.startswith("prod: top", na=False)].copy()
prod[["top", "puesto", "semilla", "min"]] = prod["mensaje"].str.extract(
    r"prod: top (\d+) \(puesto (\d+) en la BO\) semilla (\d+) lista en ([\d.]+) min")
prod["min"] = prod["min"].astype(float)
ens = bit[bit["mensaje"].str.contains("prod: ensamble", na=False)]
ens_msg = ens["mensaje"].iloc[-1] if len(ens) else ""
corte = re.search(r"corte (\d+)", ens_msg)
corte = int(corte.group(1)) if corte else None
clientes = re.search(r"\| (\d+) clientes de (\d+)", ens_msg)

eleg = wf[wf["elegido"]].copy()
fold_cols = [c for c in wf.columns if c.startswith("ganancia_f")]
meses_fold = {c: c.rsplit("_", 1)[1] for c in fold_cols}
col_jun = [c for c in fold_cols if c.endswith("202106")][0]


def bloque(patron_ini, patron_fin):
    """primer mensaje que matchea patron_ini y ultimo que matchea patron_fin"""
    a = bit[bit["mensaje"].str.contains(patron_ini, na=False, regex=True)]
    b = bit[bit["mensaje"].str.contains(patron_fin, na=False, regex=True)]
    return (a["t"].iloc[-1] if len(a) else None, b["t"].iloc[-1] if len(b) else None)


# ---------------------------------------------------------------- gráficos
plt.rcParams.update({
    "font.size": 8.5, "axes.edgecolor": "#cccccc", "axes.labelcolor": TINTA2,
    "xtick.color": TINTA2, "ytick.color": TINTA2, "axes.spines.top": False,
    "axes.spines.right": False, "axes.grid": True, "grid.color": "#ececec",
    "grid.linewidth": 0.6, "axes.axisbelow": True, "text.color": TINTA,
})


def a_imagen(fig, ancho_cm):
    buf = io.BytesIO()
    fig.savefig(buf, format="png", dpi=200, bbox_inches="tight")
    plt.close(fig)
    buf.seek(0)
    w, h = fig.get_size_inches()
    return Image(buf, width=ancho_cm * cm, height=ancho_cm * cm * h / w)


def graf_clase():
    c = clase[clase["BAJA+2"] > 0]
    meses = c["foto_mes"].astype(str).tolist()
    tests = set(part["test"].astype(str)) - {"202108"}
    col = [AZUL if m in tests else "#c5daf3" for m in meses]
    fig, ax = plt.subplots(figsize=(8, 2.6))
    ax.bar(range(len(meses)), c["BAJA+2"], color=col, width=0.8)
    for i, m in enumerate(meses):
        if m in tests:
            ax.text(i, c["BAJA+2"].iloc[i] + 15, f"{c['BAJA+2'].iloc[i]}", ha="center",
                    va="bottom", fontsize=7.5, color=TINTA)
    ax.set_xticks(range(0, len(meses), 3))
    ax.set_xticklabels(meses[::3], fontsize=7)
    ax.set_ylabel("clientes BAJA+2")
    ax.grid(axis="x", visible=False)
    ax.set_title("BAJA+2 por mes (oscuros: meses de test de los folds)", loc="left", fontsize=9)
    return a_imagen(fig, 16.5)


def graf_bo():
    fig, ax = plt.subplots(figsize=(8, 2.8))
    for _, r in bo.iterrows():
        vals = [float(v) for v in str(r["metricas_maldicion"]).split(";")]
        if len(vals) > 1:
            ax.plot([r["iter"]] * len(vals), vals, "o", ms=3.5, color="#c5daf3", zorder=2)
    ax.plot(bo["iter"], bo["metrica"], "o", ms=6, color=AZUL, zorder=3,
            markeredgecolor="white", markeredgewidth=1, label="métrica (peor de la maldición)")
    ax.plot(bo["iter"], bo["metrica"].cummax(), color=TINTA2, lw=1.2, drawstyle="steps-post",
            label="mejor hasta ahí", zorder=1)
    n_init = int(cfg("init", 12))
    ax.axvline(n_init + 0.5, color=GRIS, lw=0.8, ls="--")
    ax.text(n_init + 0.7, ax.get_ylim()[0] + 0.5, "bayesiana", fontsize=7, color=TINTA2)
    ax.text(n_init + 0.3, ax.get_ylim()[0] + 0.5, "diseño inicial", fontsize=7,
            color=TINTA2, ha="right")
    ax.set_xlabel("evaluación")
    ax.set_ylabel("ganancia (M)")
    ax.set_xticks(bo["iter"])
    ax.legend(frameon=False, fontsize=7.5, loc="lower right")
    ax.set_title(f"Bayesiana en el fold de la BO (test {part.loc[part.particion == 'fold3', 'test'].iloc[0]}); "
                 "puntos claros: cada semilla de la maldición", loc="left", fontsize=9)
    return a_imagen(fig, 16.5)


def graf_wf():
    fig, axs = plt.subplots(1, len(fold_cols), figsize=(8, 2.7), sharey=False)
    w = wf.sort_values("rank_wf")
    for ax, c in zip(axs, fold_cols):
        y = range(len(w))
        ax.barh(list(y), w[c], color=[AZUL if e else "#d5d5d5" for e in w["elegido"]], height=0.7)
        ax.set_yticks(list(y))
        ax.set_yticklabels([f"BO {r}" for r in w["rank_bo"]], fontsize=7)
        ax.invert_yaxis()
        lo = w[c].min()
        ax.set_xlim(lo * 0.97, w[c].max() * 1.01)
        ax.set_title(f"test {meses_fold[c]}", fontsize=8.5, loc="left")
        ax.grid(axis="y", visible=False)
        ax.tick_params(axis="x", labelsize=7)
    axs[0].set_ylabel("orden del walk-forward")
    fig.suptitle("Ganancia por fold (M, 1 semilla); azul: los 5 elegidos. Ojo: cada panel tiene su escala",
                 x=0.01, ha="left", fontsize=9)
    fig.tight_layout()
    return a_imagen(fig, 16.5)


def graf_imp():
    t = imp.head(20).iloc[::-1]
    fig, ax = plt.subplots(figsize=(8, 3.6))
    ax.barh(t["Feature"], t["Gain"] * 100, color=AZUL, height=0.65)
    ax.set_xlabel("% del Gain total")
    ax.tick_params(axis="y", labelsize=7)
    ax.grid(axis="y", visible=False)
    ax.set_title("Top 20 variables por Gain (modelo top 1, primera semilla)", loc="left", fontsize=9)
    return a_imagen(fig, 15)


# ---------------------------------------------------------------- estilos
ss = getSampleStyleSheet()
H1 = ParagraphStyle("h1", parent=ss["Heading1"], fontSize=17, spaceAfter=4, textColor=TINTA)
H2 = ParagraphStyle("h2", parent=ss["Heading2"], fontSize=12.5, spaceBefore=10, spaceAfter=4,
                    textColor=colors.HexColor(AZUL))
P = ParagraphStyle("p", parent=ss["BodyText"], fontSize=9, leading=12.2, alignment=TA_LEFT)
PS = ParagraphStyle("ps", parent=P, fontSize=7.8, leading=10, textColor=colors.HexColor(TINTA2))
CEL = ParagraphStyle("cel", parent=P, fontSize=7.6, leading=9.4)
BUL = ParagraphStyle("bul", parent=P, leftIndent=10, bulletIndent=0)


def tabla(filas, anchos, resaltar=None, num_desde=1, zebra=True):
    data = [[Paragraph(f"<b>{c}</b>", CEL) for c in filas[0]]]
    for f in filas[1:]:
        data.append([Paragraph(str(c), CEL) for c in f])
    t = Table(data, colWidths=[a * cm for a in anchos], repeatRows=1)
    st = [("LINEBELOW", (0, 0), (-1, 0), 0.8, colors.HexColor(TINTA2)),
          ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
          ("TOPPADDING", (0, 0), (-1, -1), 2), ("BOTTOMPADDING", (0, 0), (-1, -1), 2),
          ("LEFTPADDING", (0, 0), (-1, -1), 3), ("RIGHTPADDING", (0, 0), (-1, -1), 3)]
    if zebra:
        for i in range(1, len(data)):
            if i % 2 == 0:
                st.append(("BACKGROUND", (0, i), (-1, i), colors.HexColor("#f5f5f5")))
    for i in resaltar or []:
        st.append(("BACKGROUND", (0, i), (-1, i), colors.HexColor("#e3eefb")))
    t.setStyle(TableStyle(st))
    return t


def tarjetas(items):
    celdas = [[Paragraph(f"<font size=7.5 color='{TINTA2}'>{a}</font><br/>"
                         f"<font size=15><b>{b}</b></font><br/>"
                         f"<font size=7 color='{TINTA2}'>{c}</font>", P) for a, b, c in items]]
    t = Table(celdas, colWidths=[17.0 / len(items) * cm] * len(items))
    t.setStyle(TableStyle([("BOX", (0, 0), (-1, -1), 0.5, colors.HexColor("#dddddd")),
                           ("INNERGRID", (0, 0), (-1, -1), 0.5, colors.HexColor("#dddddd")),
                           ("VALIGN", (0, 0), (-1, -1), "TOP"),
                           ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 6)]))
    return t


def m(x, d=1):
    return f"{x:,.{d}f}".replace(",", "X").replace(".", ",").replace("X", ".")


# ---------------------------------------------------------------- contenido
E = []
primigenia = cfg("semilla_primigenia")
E.append(Paragraph(f"Informe de la corrida <font name='Courier'>{NOMBRE}</font>", H1))
E.append(Paragraph(
    f"Segunda competencia DMEyF: predicción de BAJA+2 en 202108 con "
    f"<font name='Courier'>segunda_competencia/baseline_mejorado.R</font>, "
    f"semilla primigenia {primigenia}. Datos tomados de la carpeta del experimento "
    f"(respaldo en el bucket). Generado el {datetime.now():%d/%m/%Y %H:%M}.", PS))
E.append(Spacer(1, 6))

jun_prom = eleg[col_jun].mean()
E.append(tarjetas([
    ("Ganancia en 202106 (junio)", f"{m(jun_prom)} M",
     f"promedio de los 5 elegidos, 1 semilla c/u (rango {m(eleg[col_jun].min())}–{m(eleg[col_jun].max())})"),
    ("Ganancia esperada (3 folds)", f"{m(eleg['ganancia_promedio'].mean())} M",
     "promedio de 202106, 202105 y 202104; es la que informa la bitácora"),
    ("Mejor de la bayesiana", f"{m(bo['metrica'].max())} M",
     f"en {part.loc[part.particion == 'fold3', 'test'].iloc[0]}, el mes donde se eligieron los hiperparámetros"),
    ("Producción", f"{len(prod)} modelos",
     f"{eleg.shape[0]} configuraciones × {int(cfg('semillas', 10))} semillas; corte {m(corte, 0) if corte else '?'}"),
]))
E.append(Spacer(1, 8))

E.append(Paragraph("Resumen", H2))
fin = bit[bit["mensaje"].str.startswith("Fin etapa", na=False)]
estado = (f"La corrida <b>terminó</b> el {fin['t'].iloc[-1]:%d/%m %H:%M} UTC y dejó las entregas en "
          f"<font name='Courier'>entregas/</font>." if len(fin) else "La corrida <b>no terminó</b>.")
E.append(Paragraph(estado, P))
for txt in [
    f"<b>¿Cuánto gana en junio?</b> Los 5 elegidos, con una sola semilla, ganan entre "
    f"{m(eleg[col_jun].min())} y {m(eleg[col_jun].max())} M en 202106 (promedio {m(jun_prom)} M). "
    "Ese es el número para comparar contra la ganancia del baseline en 202106.",
    f"<b>Por qué la «ganancia esperada» da {m(eleg['ganancia_promedio'].mean())} M:</b> promedia tres "
    "meses que tienen muchos BAJA+2 distintos. 202105 tiene 870 BAJA+2 y da ~312 M; 202104 tiene 1.139 "
    "y da ~585 M. El promedio queda bajo por mayo, no porque el modelo sea peor. No se puede comparar "
    "contra una ganancia de un solo mes.",
    "<b>La bayesiana es optimista:</b> eligió los hiperparámetros mirando 202104, así que su ~581 M "
    "no estima nada fuera de ese mes. El walk-forward mide en meses que la bayesiana no vio "
    f"(columna «no vistos»: {m(eleg['ganancia_promedio_no_vistos'].mean())} M, promedio de 202106 y 202105).",
    "<b>Producción usa 10 semillas por configuración</b> (el walk-forward, 1), así que lo esperable es "
    "que el ensamble gane algo más que las estimaciones de arriba.",
]:
    E.append(Paragraph(txt, BUL, bulletText="•"))

# ---- particiones
E.append(Paragraph("Diseño de la corrida", H2))
E.append(Paragraph(
    f"Ventana de {cfg('ventana_meses')} meses, gap de {cfg('gap_meses')} mes, undersampling "
    f"{cfg('undersampling')} de CONTINUA en los meses de entrenamiento (los meses de test van enteros). "
    f"Ganancia: +{m(int(cfg('acierto')) / 1e6, 4)} M por BAJA+2 acertado, {m(int(cfg('error')) / 1e6, 4)} M "
    f"por envío errado. La ganancia que se informa está <b>suavizada</b> con una media móvil de "
    f"{cfg('ventana_suavizado')} envíos alrededor del máximo (la «cruda» es el máximo sin suavizar).", P))
E.append(Spacer(1, 4))
filas = [["Partición", "Entrena", "Meses", "Gap", "Test", "Para qué"]]
uso = {"fold1": "walk-forward", "fold2": "walk-forward", "fold3": "bayesiana y walk-forward",
       "produccion": "modelos finales"}
for _, r in part.iterrows():
    filas.append([r["particion"], r["entrena"], r["meses_train"], r["gap"], r["test"], uso.get(r["particion"], "")])
E.append(tabla(filas, [2.4, 3.2, 1.4, 1.6, 1.6, 5.0]))

E.append(Paragraph("Datos y feature engineering", H2))
msgs_datos = bit[bit["mensaje"].str.startswith("datos:", na=False)]["mensaje"].drop_duplicates().tolist()
interes = [x for x in msgs_datos if re.search(r"borradas|data quality|FE intrames|undersampling|lags|intervalo de prediccion|cache grabada", x)]
for x in interes:
    x = x.replace("datos: ", "")
    if x.startswith("FE intrames"):
        x = x.split(":")[0] + " (ratios y totales de tarjetas, payroll, patrimonio, transacciones)"
    E.append(Paragraph(x, BUL, bulletText="•"))
E.append(Paragraph(
    f"Resultado: {m(int(meta['filas']), 0)} filas × {meta['columnas']} columnas "
    f"({meta['columnas_para_entrenar']} para entrenar). La media histórica se verificó contra Exp_24 "
    "y a mano en 3 clientes: " + ("<b>todo OK</b>." if all(("OK" in v) or ("0.00e+00" in v) for v in verif)
                                  else "<b>hay diferencias, revisar</b>."), P))
E.append(Spacer(1, 4))
E.append(KeepTogether([graf_clase(), Paragraph(
    "Este gráfico explica por qué la ganancia cambia tanto de un mes a otro: el techo de ganancia de "
    "cada mes depende de cuántos BAJA+2 hay para encontrar.", PS)]))

# ---- bayesiana
E.append(Paragraph("Bayesiana", H2))
E.append(Paragraph(
    f"{cfg('init')} puntos de diseño inicial + {cfg('iteraciones')} bayesianos = {len(bo)} evaluaciones, "
    f"fold 3. Se buscan <font name='Courier'>num_iterations</font> (128–3000), "
    "<font name='Courier'>num_leaves</font> (32–2048) y <font name='Courier'>min_sum_hessian_in_leaf</font> "
    "(1e-4 a 10, escala log). Learning rate fijo 0,05, feature_fraction 0,5, bynode 0,2, max_bin 31. "
    f"<b>Maldición del ganador</b> (k = {cfg('kmaldicion')}): cuando un punto supera al mejor hasta ese "
    "momento se reentrena con otras semillas y se queda con el <b>peor</b> valor, para no premiar a uno "
    "que ganó por suerte. Por eso algunas filas tienen 4 valores y otras 1.", P))
E.append(Spacer(1, 4))
E.append(graf_bo())
filas = [["#", "iteraciones", "hojas", "min_hessian", "métrica (M)", "envíos", "semillas (M)", "min"]]
res = []
for i, (_, r) in enumerate(bo.iterrows(), start=1):
    vals = str(r["metricas_maldicion"]).split(";")
    sem = " / ".join(m(float(v)) for v in vals) if len(vals) > 1 else "–"
    filas.append([int(r["iter"]), int(r["num_iterations"]), int(r["num_leaves"]),
                  f"{r['min_sum_hessian_in_leaf']:.2e}", m(r["metrica"]), m(r["envios"], 0), sem,
                  m(r["minutos"], 0)])
    if r["iter"] in set(eleg["iter_bo"]):
        res.append(i)
E.append(tabla(filas, [0.7, 1.8, 1.2, 1.9, 1.9, 1.4, 6.4, 1.1], resaltar=res))
E.append(Paragraph(f"Resaltadas: las 5 que terminaron elegidas en producción. "
                   f"Tiempo total de la bayesiana: {hm(bo['minutos'].sum())}.", PS))
E.append(Spacer(1, 4))
E.append(Paragraph("<b>Avisos de borde.</b> El mejor punto quedó pegado al límite de la búsqueda, "
                   "así que el óptimo puede estar afuera del rango:", P))
for b in bordes:
    E.append(Paragraph(b, BUL, bulletText="•"))

# ---- walk-forward
E.append(Paragraph("Walk-forward", H2))
E.append(Paragraph(
    f"Los {len(wf)} mejores de la bayesiana se entrenan en los 3 folds con 1 semilla "
    f"({wf_log['semilla'].iloc[0]}) y se eligen los {len(eleg)} de mayor ganancia promedio. "
    "«No vistos» promedia solo 202106 y 202105, los meses que la bayesiana no miró; es la estimación "
    "más honesta.", P))
E.append(Spacer(1, 4))
filas = [["WF", "BO", "iter", "iteraciones", "hojas", "202106", "202105", "202104", "promedio", "no vistos", "envíos jun."]]
res = []
for i, (_, r) in enumerate(wf.sort_values("rank_wf").iterrows(), start=1):
    filas.append([int(r["rank_wf"]), int(r["rank_bo"]), int(r["iter_bo"]), int(r["num_iterations"]),
                  int(r["num_leaves"]), m(r["ganancia_f1_202106"]), m(r["ganancia_f2_202105"]),
                  m(r["ganancia_f3_202104"]), f"<b>{m(r['ganancia_promedio'])}</b>",
                  m(r["ganancia_promedio_no_vistos"]), m(r["envios_f1_202106"], 0)])
    if r["elegido"]:
        res.append(i)
filas.append(["", "", "", "", "<b>prom.</b>", f"<b>{m(eleg[col_jun].mean())}</b>",
              f"<b>{m(eleg['ganancia_f2_202105'].mean())}</b>", f"<b>{m(eleg['ganancia_f3_202104'].mean())}</b>",
              f"<b>{m(eleg['ganancia_promedio'].mean())}</b>", f"<b>{m(eleg['ganancia_promedio_no_vistos'].mean())}</b>", ""])
E.append(tabla(filas, [0.8, 0.8, 0.8, 1.7, 1.1, 1.5, 1.5, 1.5, 1.7, 1.6, 1.8], resaltar=res))
E.append(Paragraph("Ganancias en millones. Resaltados: los elegidos. Última fila: promedio de los elegidos.", PS))
E.append(Spacer(1, 6))
E.append(KeepTogether([graf_wf()]))
d_jun = wf.sort_values("rank_wf")
E.append(Paragraph(
    f"Las diferencias entre configuraciones son chicas comparadas con las diferencias entre meses: en junio "
    f"van de {m(wf[col_jun].min())} a {m(wf[col_jun].max())} M, y en 202104 el orden casi no se parece al "
    "de junio. Con 1 semilla, buena parte de esa diferencia es ruido.", P))

# ---- producción
E.append(Paragraph("Producción", H2))
E.append(Paragraph(
    f"Entrena en {part.loc[part.particion == 'produccion', 'entrena'].iloc[0]} y predice "
    f"{part.loc[part.particion == 'produccion', 'test'].iloc[0]}"
    + (f" ({m(int(clientes.group(1)), 0)} clientes)" if clientes else "")
    + f". Ensamble: promedio de probabilidades de {len(prod)} modelos. Entregas con cortes 10.000 a 12.000; "
    f"la principal (<font name='Courier'>entrega_{corte}_Predicted.csv</font>) envía a los primeros "
    f"{m(corte, 0)}.", P))
E.append(Spacer(1, 4))
filas = [["Top", "Puesto BO", "iteraciones", "hojas", "min_hessian", "Modelos", "min / modelo", "Total"]]
for t, g in prod.groupby("top", sort=False):
    r = eleg.iloc[int(t) - 1]
    filas.append([t, g["puesto"].iloc[0], int(r["num_iterations"]), int(r["num_leaves"]),
                  f"{r['min_sum_hessian_in_leaf']:.2e}", len(g), m(g["min"].mean()), hm(g["min"].sum())])
E.append(tabla(filas, [1.0, 1.8, 1.8, 1.4, 2.2, 1.6, 2.2, 2.4]))
E.append(Paragraph("Semillas de producción: " + ", ".join(prod["semilla"].drop_duplicates()) + ".", PS))

# ---- cronología
E.append(Paragraph("Cronología", H2))
inicios = bit[bit["mensaje"].str.startswith("Inicio etapa", na=False)]["t"].tolist()
d0, d1 = bloque("cache grabada", "cache grabada")
d0 = bit[bit["mensaje"].str.contains("datos: lectura START", na=False)]["t"].iloc[-1]
b0, b1 = bloque("bo: START", r"bo: evaluacion")
w0 = bit[bit["mensaje"].str.contains("wf: .* entrenamientos en total", na=False, regex=True)]["t"].iloc[-1]
w1 = bit[bit["mensaje"].str.contains("wf: elegidos", na=False)]["t"].iloc[-1]
p0 = bit[bit["mensaje"].str.contains("prod: .* modelos en total", na=False, regex=True)]["t"].iloc[-1]
p1 = bit[bit["mensaje"].str.contains("prod: ensamble", na=False)]["t"].iloc[-1]
filas = [["Etapa", "Desde (UTC)", "Hasta (UTC)", "Duración", "Qué hizo"]]
for nom, a, b, que in [
    ("datos", d0, d1, f"caché de {m(int(meta['filas']), 0)} × {meta['columnas']}"),
    ("bayesiana", b0, b1, f"{len(bo)} evaluaciones"),
    ("walk-forward", w0, w1, f"{len(wf_log)} entrenamientos"),
    ("producción", p0, p1, f"{len(prod)} modelos + ensamble"),
]:
    filas.append([nom, f"{a:%d/%m %H:%M}", f"{b:%d/%m %H:%M}", hm((b - a).total_seconds() / 60), que])
E.append(tabla(filas, [2.6, 2.6, 2.6, 2.6, 6.0]))
E.append(Spacer(1, 4))
E.append(Paragraph(
    f"El script arrancó {len(inicios)} veces (" + ", ".join(f"{t:%d/%m %H:%M}" for t in inicios) +
    "). Gracias a los checkpoints cada arranque siguió donde quedó el anterior. La memoria libre nunca "
    f"bajó de {m(bit['memLibreGB'].astype(float).min())} GB.", P))

# ---- observaciones
E.append(Paragraph("Observaciones y problemas", H2))
obs = []
if any("12 + 18 = 30" in x for x in bit["mensaje"].dropna()):
    obs.append("<b>La bayesiana se pidió de 30 evaluaciones y quedó en 18.</b> Arrancó con 12 + 18 = 30. "
               "Con 18 hechas se cambió la configuración a 12 + 6 = 18 (está "
               "<font name='Courier'>config_usada_30evals.yaml</font>) y al relanzar se salteó: las 18 ya hechas "
               "se reutilizaron tal cual.")
if os.path.exists(ruta("commit_todo.txt")) and "SIN COMMITEAR" in open(ruta("commit_todo.txt")).read():
    obs.append("<b>El último arranque corrió con cambios sin commitear</b> en "
               "<font name='Courier'>segunda_competencia/</font> (ver <font name='Courier'>commit_todo.txt</font>). "
               "Para reproducirla exacta hay que saber qué cambios eran (probablemente el 30 a 18).")
if bordes:
    obs.append("<b>Óptimo en el borde:</b> el mejor punto tiene num_iterations casi en 3000 y "
               "min_sum_hessian_in_leaf casi en 1e-4. Para otra corrida conviene ampliar esos rangos.")
if imp is not None and imp["Cover"].isna().all():
    obs.append("<b>Importancia de variables: el Cover salió vacío.</b> La función "
               "<font name='Courier'>importancia_lgbm</font> lee el modelo de a 20.000 líneas. Cuando las "
               "líneas de un mismo árbol quedan en pedazos distintos, Cover se desalinea (es el warning "
               "«Item 3 has … rows» del final del log). Gain y Frequency salen de líneas contiguas y se ven "
               "bien. No afecta la predicción ni las entregas.")
if imp is not None and "foto_mes" in imp["Feature"].head(30).tolist():
    pos = imp["Feature"].tolist().index("foto_mes") + 1
    obs.append(f"<b>foto_mes se usa como variable</b> y está en el puesto {pos} por Gain. En producción "
               "202108 queda fuera del rango de entrenamiento, así que los árboles lo tratan como el mes "
               "más alto que vieron. Conviene confirmar que es a propósito.")
obs.append("Los primeros arranques dicen «Respaldo … (CON ERRORES)» porque el bucket todavía no tenía "
           "nada para bajar. Desde el 06/12 el respaldo funcionó sin errores.")
for o in obs:
    E.append(Paragraph(o, BUL, bulletText="•"))

if imp is not None:
    E.append(Spacer(1, 6))
    E.append(KeepTogether([Paragraph("Importancia de variables", H2), graf_imp(),
                           Paragraph("Dominan la actividad transaccional (ctrx_quarter y su versión "
                                     "normalizada por antigüedad, con lags) y los saldos y el payroll.", PS)]))

E.append(Paragraph("Archivos de la corrida", H2))
E.append(Paragraph(
    f"En <font name='Courier'>exp/{NOMBRE}/</font> y en el bucket: BO_log.txt, BO_top.txt, BO_bordes.txt, "
    "WF_log.txt, WF_reporte.txt, WF_elegidos.txt, pred/ (50 predicciones), prediccion_202108.csv, "
    "entregas/, bitacora_*.txt, config_usada.yaml, datos/.", P))


def pie(canv, doc):
    canv.saveState()
    canv.setFont("Helvetica", 7)
    canv.setFillColor(colors.HexColor(TINTA2))
    canv.drawString(2 * cm, 1.2 * cm, f"{NOMBRE} · baseline_mejorado.R")
    canv.drawRightString(A4[0] - 2 * cm, 1.2 * cm, f"página {doc.page}")
    canv.restoreState()


doc = SimpleDocTemplate(SALIDA, pagesize=A4, leftMargin=2 * cm, rightMargin=2 * cm,
                        topMargin=1.6 * cm, bottomMargin=1.8 * cm, title=f"Informe {NOMBRE}")
doc.build(E, onFirstPage=pie, onLaterPages=pie)
print("PDF:", SALIDA)
