"""PDF que compara dos corridas de baseline_mejorado.R (p. ej. bm_170383 contra epic_170383).

    uv run --no-project --with reportlab --with matplotlib --with pandas --with scipy \
        python segunda_competencia/informe_comparacion.py <carpeta_A> <carpeta_B> <salida.pdf>

Cada carpeta es la del experimento (o una copia del bucket) con BO_log.txt, WF_reporte.txt,
WF_log.txt, bitacora_*.txt, config_usada.yaml, datos/huella.yaml, importancia_top1_*.txt y
prediccion_202108.csv.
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
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import cm
from reportlab.platypus import (Image, KeepTogether, Paragraph, SimpleDocTemplate,
                                Spacer, Table, TableStyle)
from scipy.stats import spearmanr

DIR_A, DIR_B, SALIDA = sys.argv[1:4]
AZUL, NARANJA, GRIS = "#257de0", "#f47230", "#9c9c9c"
TINTA, TINTA2 = "#191919", "#666666"
MESES = ["202106", "202105", "202104"]


def fecha(s):
    return datetime.strptime(str(s), "%Y%m%d.%H%M%S")


def hm(minutos):
    h, mi = divmod(int(round(minutos)), 60)
    return f"{h} h {mi:02d} min" if h else f"{mi} min"


def m(x, d=1):
    return f"{x:,.{d}f}".replace(",", "X").replace(".", ",").replace("X", ".")


def cargar(d):
    r = {"dir": d, "nombre": os.path.basename(os.path.normpath(d))}
    r["bo"] = pd.read_csv(os.path.join(d, "BO_log.txt"), sep="\t")
    r["wf"] = pd.read_csv(os.path.join(d, "WF_reporte.txt"), sep="\t")
    r["wf_log"] = pd.read_csv(os.path.join(d, "WF_log.txt"), sep="\t", dtype={"semilla": str})
    bit = pd.concat([pd.read_csv(a, sep="\t", dtype=str) for a in sorted(glob.glob(os.path.join(d, "bitacora_*.txt")))])
    bit["t"] = bit["fecha"].map(fecha)
    r["bit"] = bit
    r["cfg"] = open(os.path.join(d, "config_usada.yaml"), encoding="utf-8").read()
    r["huella"] = open(os.path.join(d, "datos", "huella.yaml"), encoding="utf-8").read()
    imp = sorted(glob.glob(os.path.join(d, "importancia_top1_*.txt")))
    r["imp"] = pd.read_csv(imp[0], sep="\t") if imp else None
    r["pred"] = pd.read_csv(os.path.join(d, "prediccion_202108.csv"))
    r["eleg"] = r["wf"][r["wf"]["elegido"]]
    prod = bit[bit["mensaje"].str.startswith("prod: top", na=False)].copy()
    prod["min"] = prod["mensaje"].str.extract(r"lista en ([\d.]+) min")[0].astype(float)
    r["prod"] = prod
    ens = bit[bit["mensaje"].str.contains("prod: ensamble", na=False)]["mensaje"]
    c = re.search(r"corte (\d+)", ens.iloc[-1]) if len(ens) else None
    r["corte"] = int(c.group(1)) if c else 11000
    # hiperparametros buscados = columnas del BO_log entre iter y metrica
    cols = list(r["bo"].columns)
    r["hp"] = cols[cols.index("iter") + 1: cols.index("metrica")]
    return r


def cfg(r, clave, seccion=None):
    txt = r["cfg"]
    if seccion:
        s = re.search(rf"^{seccion}:\n((?:[ ].*\n?)*)", txt, re.M)
        txt = s.group(1) if s else ""
    mm = re.search(rf"^\s*{clave}:\s*(.+)$", txt, re.M)
    return mm.group(1).strip() if mm else "–"


def rango(r, hp):
    s = re.search(rf"^\s+{hp}:\n\s+min:\s*(\S+)\n\s+max:\s*(\S+)", r["cfg"], re.M)
    return f"{s.group(1)} – {s.group(2)}" if s else "–"


A, B = cargar(DIR_A), cargar(DIR_B)
NA, NB = A["nombre"], B["nombre"]
mismos_datos = A["huella"] == B["huella"]


def g_mes(r, mes, col="ganancia_f"):
    c = [x for x in r["wf"].columns if x.startswith(col) and x.endswith(mes)][0]
    return c


def prom_eleg(r, mes):
    return r["eleg"][g_mes(r, mes)].mean()


def nv(r):
    return r["eleg"]["ganancia_promedio_no_vistos"].mean()


def gp(r):
    return r["eleg"]["ganancia_promedio"].mean()


def n_sem_wf(r):
    return len(str(r["wf_log"]["semilla"].iloc[0]).split(";"))


def etapas(r):
    bit = r["bit"]
    def ult(pat):
        x = bit[bit["mensaje"].str.contains(pat, na=False, regex=True)]["t"]
        return x.iloc[-1] if len(x) else None
    bo_min = r["bo"]["minutos"].sum()
    wf_min = (ult("wf: elegidos") - ult(r"wf: .* entrenamientos en total")).total_seconds() / 60
    pr_min = (ult("prod: ensamble") - ult(r"prod: .* modelos en total")).total_seconds() / 60
    return bo_min, wf_min, pr_min


# predicciones
P = A["pred"].merge(B["pred"], on="numero_de_cliente", suffixes=("_a", "_b"))
rho = spearmanr(P["prob_a"], P["prob_b"]).correlation
ks = list(range(1000, 20001, 1000))


def solape(k):
    sa = set(A["pred"].nsmallest(k, "posicion")["numero_de_cliente"])
    sb = set(B["pred"].nsmallest(k, "posicion")["numero_de_cliente"])
    return len(sa & sb) / k


sol = [solape(k) for k in ks]
corte = A["corte"]
sol_corte = solape(corte)


# ---------------------------------------------------------------- robustez
def robustez(r):
    d = r["dir"]
    x = {}
    vals = [[float(v) for v in str(t).split(";")] for t in r["bo"]["metricas_maldicion"]]
    sds = [pd.Series(v).std() for v in vals if len(v) > 1]
    x["sd_semilla_unidad"] = (sum(v * v for v in sds) / len(sds)) ** 0.5   # pooled
    x["n_maldicion"] = len(sds)
    x["ksem"] = n_sem_wf(r)
    x["sd_semilla_modelo"] = x["sd_semilla_unidad"] * x["ksem"] ** 0.5      # aprox., semillas independientes
    x["peor_no_visto"] = min(prom_eleg(r, "202106"), prom_eleg(r, "202105"))
    x["nv"] = nv(r)
    x["sd_cand_nv"] = r["wf"]["ganancia_promedio_no_vistos"].std()
    x["rango_cand_nv"] = r["wf"]["ganancia_promedio_no_vistos"].max() - r["wf"]["ganancia_promedio_no_vistos"].min()
    from scipy.stats import spearmanr as _sp
    x["rho_jun_may"] = _sp(r["wf"][g_mes(r, "202106")], r["wf"][g_mes(r, "202105")]).correlation
    eu, em, ec = (os.path.join(d, f) for f in ("estab_uno.txt", "estab_mitades.txt", "estab_configs.txt"))
    x["uno"] = pd.read_csv(eu, sep="\t")["solape_con_ensamble"] if os.path.exists(eu) else None
    mt = pd.read_csv(em, sep="\t") if os.path.exists(em) else None
    x["mitades"] = mt["solape_mitades"] if mt is not None else None
    x["por_mitad"] = int(mt["modelos_por_mitad"].iloc[0]) if mt is not None else None
    x["configs"] = pd.read_csv(ec, sep="\t")["solape"] if os.path.exists(ec) else None
    return x


RA, RB = robustez(A), robustez(B)


def p_gana(mes):
    """proporcion de pares (candidato A, candidato B) en que A gana en ese mes"""
    a = A["wf"][g_mes(A, mes)].tolist(); b = B["wf"][g_mes(B, mes)].tolist()
    return sum((u > v) + 0.5 * (u == v) for u in a for v in b) / (len(a) * len(b))


# criterios: (nombre, valor A, valor B, formato, mayor_es_mejor, nota)
CRIT = [
    ("Peor mes no visto (lo elegido)", RA["peor_no_visto"], RB["peor_no_visto"], lambda v: f"{m(v)} M", True,
     "mín(202106, 202105)"),
    ("Promedio no visto (lo elegido)", RA["nv"], RB["nv"], lambda v: f"{m(v)} M", True, "202106 y 202105"),
    ("Ruido por semilla de 1 modelo", RA["sd_semilla_modelo"], RB["sd_semilla_modelo"], lambda v: f"~{m(v)} M", False,
     "desvío de la maldición × √semillas"),
]
if RA["uno"] is not None and RB["uno"] is not None:
    CRIT += [
        ("1 modelo vs. su ensamble (top 11.000)", RA["uno"].mean(), RB["uno"].mean(), lambda v: f"{m(v * 100)} %", True,
         "cuánto se parece cada modelo suelto al ensamble final"),
        ("Mitad vs. mitad de semillas (top 11.000)", RA["mitades"].mean(), RB["mitades"].mean(),
         lambda v: f"{m(v * 100)} %", True, "cuánto cambia la entrega si cambiás las semillas"),
    ]
CRIT.append(("Dispersión entre candidatos (no vistos)", RA["sd_cand_nv"], RB["sd_cand_nv"], lambda v: f"{m(v)} M", False,
             "desvío de los 10 del WF; favorece al que usa más semillas"))
gana = [(NA if (va > vb) == mayor else NB) if va != vb else "empate" for _, va, vb, _, mayor, _ in CRIT]
votos_A, votos_B = gana.count(NA), gana.count(NB)
GANADOR = NA if votos_A > votos_B else NB if votos_B > votos_A else None
PERDEDOR = NB if GANADOR == NA else NA if GANADOR == NB else None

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


def graf_meses():
    """por mes: los 10 candidatos del WF de cada corrida (puntos) y lo elegido (marca grande)"""
    fig, axs = plt.subplots(1, 3, figsize=(8, 2.8))
    for ax, mes in zip(axs, MESES):
        for i, (r, col, lab) in enumerate([(A, AZUL, NA), (B, NARANJA, NB)]):
            c = g_mes(r, mes)
            x = [i + (j - 4.5) * 0.035 for j in range(len(r["wf"]))]
            ax.scatter(x, r["wf"][c], s=14, color=col, alpha=0.35, linewidths=0, zorder=2)
            ax.scatter([i], [r["eleg"][c].mean()], s=70, color=col, edgecolors="white",
                       linewidths=1.2, zorder=3, label=lab)
            ax.text(i + 0.22, r["eleg"][c].mean(), m(r["eleg"][c].mean()), va="center", fontsize=7.5)
        ax.set_xlim(-0.5, 1.8)
        ax.set_xticks([0, 1])
        ax.set_xticklabels([NA.split("_")[0], NB.split("_")[0]])
        ax.grid(axis="x", visible=False)
        ax.set_title(f"test {mes}" + ("  (mes de la BO)" if mes == "202104" else ""), fontsize=8.5, loc="left")
    axs[0].set_ylabel("ganancia (M)")
    fig.suptitle("Ganancia por mes. Punto grande: promedio de lo elegido; puntos chicos: los 10 candidatos del "
                 "walk-forward. Cada panel tiene su escala", x=0.01, ha="left", fontsize=8.5)
    fig.tight_layout()
    return a_imagen(fig, 16.5)


def graf_bo():
    fig, ax = plt.subplots(figsize=(8, 2.5))
    for r, col in [(A, AZUL), (B, NARANJA)]:
        ax.plot(r["bo"]["iter"], r["bo"]["metrica"], "o", ms=4.5, color=col, alpha=0.55, markeredgewidth=0)
        ax.plot(r["bo"]["iter"], r["bo"]["metrica"].cummax(), color=col, lw=1.6, drawstyle="steps-post",
                label=f"{r['nombre']} (mejor hasta ahí)")
    ax.set_xlabel("evaluación")
    ax.set_ylabel("ganancia en 202104 (M)")
    ax.set_xticks(range(1, max(len(A["bo"]), len(B["bo"])) + 1))
    ax.legend(frameon=False, fontsize=7.5, loc="lower right")
    ax.set_title("Bayesiana: métrica de cada evaluación (peor de la maldición)", loc="left", fontsize=9)
    return a_imagen(fig, 16.5)


def graf_solape():
    fig, ax = plt.subplots(figsize=(8, 2.3))
    ax.plot(ks, [s * 100 for s in sol], color=AZUL, lw=2)
    ax.axvline(corte, color=GRIS, lw=0.8, ls="--")
    ax.annotate(f"corte {m(corte, 0)}: {m(sol_corte * 100)} %", (corte, sol_corte * 100),
                xytext=(8, -14), textcoords="offset points", fontsize=7.5)
    ax.set_xlabel("primeros k clientes de cada ranking")
    ax.set_ylabel("% en común")
    ax.set_ylim(min(sol) * 100 - 3, 100)
    ax.set_title("Cuántos clientes comparten los primeros k de cada predicción de 202108", loc="left", fontsize=9)
    return a_imagen(fig, 16.5)


def graf_robustez():
    fig, axs = plt.subplots(1, 2, figsize=(8, 2.6))
    for ax, clave, tit in [(axs[0], "uno", "Cada modelo suelto vs. su ensamble final"),
                           (axs[1], "mitades", "Ensamble de una mitad de semillas vs. la otra")]:
        for i, (R, col, nom) in enumerate([(RA, AZUL, NA), (RB, NARANJA, NB)]):
            v = R[clave] * 100
            jit = [i + ((k * 0.6180339) % 1 - 0.5) * 0.35 for k in range(len(v))]
            ax.scatter(jit, v, s=9, color=col, alpha=0.5, linewidths=0)
            ax.plot([i - 0.25, i + 0.25], [v.mean()] * 2, color=TINTA, lw=1.5)
            ax.text(i + 0.3, v.mean(), f"{m(v.mean())} %", va="center", fontsize=7.5)
        ax.set_xticks([0, 1])
        lab = [f"{NA.split('_')[0]}\n({len(RA[clave])}" + (" modelos)" if clave == "uno" else f" particiones, {RA['por_mitad']} c/u)"),
               f"{NB.split('_')[0]}\n({len(RB[clave])}" + (" modelos)" if clave == "uno" else f" particiones, {RB['por_mitad']} c/u)")]
        ax.set_xticklabels(lab, fontsize=7)
        ax.set_xlim(-0.5, 1.8)
        ax.grid(axis="x", visible=False)
        ax.set_title(tit, fontsize=8.5, loc="left")
    axs[0].set_ylabel("% de los primeros 11.000 en común")
    fig.tight_layout()
    return a_imagen(fig, 16.5)


# ---------------------------------------------------------------- estilos
ss = getSampleStyleSheet()
H1 = ParagraphStyle("h1", parent=ss["Heading1"], fontSize=17, spaceAfter=4, textColor=TINTA)
H2 = ParagraphStyle("h2", parent=ss["Heading2"], fontSize=12.5, spaceBefore=10, spaceAfter=4,
                    textColor=colors.HexColor(AZUL))
P_ = ParagraphStyle("p", parent=ss["BodyText"], fontSize=9, leading=12.2)
PS = ParagraphStyle("ps", parent=P_, fontSize=7.8, leading=10, textColor=colors.HexColor(TINTA2))
CEL = ParagraphStyle("cel", parent=P_, fontSize=7.8, leading=9.6)
BUL = ParagraphStyle("bul", parent=P_, leftIndent=10, bulletIndent=0)


def tabla(filas, anchos, resaltar=None, negrita_col0=False):
    data = [[Paragraph(f"<b>{c}</b>", CEL) for c in filas[0]]]
    for f in filas[1:]:
        data.append([Paragraph((f"<b>{c}</b>" if (j == 0 and negrita_col0) else str(c)), CEL)
                     for j, c in enumerate(f)])
    t = Table(data, colWidths=[a * cm for a in anchos], repeatRows=1)
    st = [("LINEBELOW", (0, 0), (-1, 0), 0.8, colors.HexColor(TINTA2)),
          ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
          ("TOPPADDING", (0, 0), (-1, -1), 2.5), ("BOTTOMPADDING", (0, 0), (-1, -1), 2.5),
          ("LEFTPADDING", (0, 0), (-1, -1), 3), ("RIGHTPADDING", (0, 0), (-1, -1), 3)]
    for i in range(2, len(data), 2):
        st.append(("BACKGROUND", (0, i), (-1, i), colors.HexColor("#f5f5f5")))
    for i in resaltar or []:
        st.append(("BACKGROUND", (0, i), (-1, i), colors.HexColor("#e3eefb")))
    t.setStyle(TableStyle(st))
    return t


def tarjetas(items):
    celdas = [[Paragraph(f"<font size=7.5 color='{TINTA2}'>{a}</font><br/>"
                         f"<font size=13><b>{b}</b></font><br/>"
                         f"<font size=7 color='{TINTA2}'>{c}</font>", P_) for a, b, c in items]]
    t = Table(celdas, colWidths=[17.0 / len(items) * cm] * len(items))
    t.setStyle(TableStyle([("BOX", (0, 0), (-1, -1), 0.5, colors.HexColor("#dddddd")),
                           ("INNERGRID", (0, 0), (-1, -1), 0.5, colors.HexColor("#dddddd")),
                           ("VALIGN", (0, 0), (-1, -1), "TOP"),
                           ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 6)]))
    return t


def dif(b, a):
    d = b - a
    return f"{'+' if d >= 0 else '−'}{m(abs(d))}"


def cod(s):
    return f"<font name='Courier'>{s}</font>"


# ---------------------------------------------------------------- contenido
E = []
E.append(Paragraph(f"Comparación {cod(NA)} contra {cod(NB)}", H1))
E.append(Paragraph(
    "Segunda competencia DMEyF, predicción de BAJA+2 en 202108 con "
    f"{cod('segunda_competencia/baseline_mejorado.R')}. Datos tomados de las carpetas de los "
    f"experimentos (respaldo en el bucket). Generado el {datetime.now():%d/%m/%Y %H:%M}.", PS))
E.append(Spacer(1, 6))
E.append(tarjetas([
    ("Peor mes no visto", f"{m(RA['peor_no_visto'])} / {m(RB['peor_no_visto'])}",
     f"{NA.split('_')[0]} / {NB.split('_')[0]}, en M; lo elegido de cada una"),
    ("Promedio no visto (jun + may)", f"{m(nv(A))} / {m(nv(B))}", f"diferencia {dif(nv(B), nv(A))} M"),
    ("Ruido por semilla, 1 modelo", f"~{m(RA['sd_semilla_modelo'])} / ~{m(RB['sd_semilla_modelo'])}",
     "desvío en M de un modelo suelto (aprox.)"),
    ("Mitad vs. mitad de semillas", f"{m(RA['mitades'].mean() * 100)} / {m(RB['mitades'].mean() * 100)} %",
     f"clientes en común en los primeros {m(corte, 0)} de 202108"),
]))

E.append(Paragraph("Decisión por robustez y dispersión", H2))
if GANADOR:
    E.append(Paragraph(
        f"<b>Me quedaría con {cod(GANADOR)}</b>: gana {max(votos_A, votos_B)} de los {len(CRIT)} criterios de "
        f"robustez de la tabla. En ganancia las dos empatan dentro del ruido, así que lo que decide es cuánto "
        "depende cada resultado de la suerte (semillas, mes, configuración).", P_))
else:
    E.append(Paragraph("<b>Empate</b> en los criterios de robustez.", P_))
E.append(Spacer(1, 4))
filas = [["Criterio", NA, NB, "Mejor", "Qué mide"]]
for (nom, va, vb, fmt, mayor, nota), g in zip(CRIT, gana):
    filas.append([nom, fmt(va), fmt(vb), f"<b>{g.split('_')[0]}</b>", nota])
E.append(tabla(filas, [4.6, 2.2, 2.2, 1.4, 6.6], negrita_col0=False))
E.append(Spacer(1, 4))
for t in [
    f"<b>Ruido por semilla.</b> La maldición del ganador reentrena el mismo punto con otras semillas. En "
    f"{cod(NA)} cada valor es 1 modelo y varían con desvío {m(RA['sd_semilla_unidad'])} M; en {cod(NB)} cada "
    f"valor ya es un ensamble de {RB['ksem']} modelos y aun así varían {m(RB['sd_semilla_unidad'])} M. Un modelo "
    f"suelto de {cod(NB)} (árboles de 32 hojas, learning rate ~0,6) es mucho más ruidoso: necesita decenas de "
    "semillas para llegar al ruido de uno solo de la otra.",
    f"<b>Estabilidad de la entrega.</b> Sin mirar clases: si se rearma el ensamble con la mitad de las semillas, "
    f"{cod(NA)} conserva el {m(RA['mitades'].mean() * 100)} % de los primeros {m(corte, 0)} con solo "
    f"{RA['por_mitad']} modelos por mitad; {cod(NB)} conserva el {m(RB['mitades'].mean() * 100)} % con "
    f"{RB['por_mitad']}. Es decir: la lista de {cod(NB)} depende más de qué semillas tocaron.",
    f"<b>Peor caso.</b> En los meses no vistos, lo peor de {cod(NA)} es {m(RA['peor_no_visto'])} M y lo peor de "
    f"{cod(NB)}, {m(RB['peor_no_visto'])} M. {cod(NB)} gana junio por "
    f"{m(abs(prom_eleg(B, '202106') - prom_eleg(A, '202106')))} M pero pierde mayo por "
    f"{m(abs(prom_eleg(B, '202105') - prom_eleg(A, '202105')))} M: más variable de un mes a otro.",
    f"<b>La elección dentro de cada corrida es casi azar.</b> El orden de los 10 candidatos en junio no predice "
    f"el de mayo (Spearman {m(RA['rho_jun_may'], 2)} en {cod(NA)} y {m(RB['rho_jun_may'], 2)} en {cod(NB)}). "
    + (f"{cod(NA)} se cubre de eso promediando {len(A['eleg'])} configuraciones; {cod(NB)} apuesta todo a 1."
       if len(A["eleg"]) > 1 and len(B["eleg"]) == 1 else ""),
    f"<b>A favor de {cod(NB)}:</b> sus candidatos del walk-forward están menos dispersos "
    f"(desvío {m(RB['sd_cand_nv'])} contra {m(RA['sd_cand_nv'])} M), pero eso es porque cada uno ya promedia "
    f"{RB['ksem']} semillas contra {RA['ksem']}; no es una ventaja del modelo.",
]:
    E.append(Paragraph(t, BUL, bulletText="•"))

# ---- qué cambia
E.append(Paragraph("Qué cambia entre las dos corridas", H2))
E.append(Paragraph(
    ("Las dos usan <b>la misma caché de datos</b> (misma huella: mismos meses, undersampling, FE, lags y media "
     "histórica) y los mismos folds. Solo cambia cómo se arman y se eligen los modelos:"
     if mismos_datos else "<b>Ojo: las huellas de los datos no coinciden</b>; las corridas no usan el mismo dataset."), P_))
E.append(Spacer(1, 4))


def fijo_o_busca(r, hp):
    if hp in r["hp"]:
        return f"busca {rango(r, hp)}"
    return f"fijo {cfg(r, hp, 'lgbm')}"


filas = [["", NA, NB]]
for hp in ["num_iterations", "num_leaves", "learning_rate", "min_sum_hessian_in_leaf"]:
    filas.append([hp, fijo_o_busca(A, hp), fijo_o_busca(B, hp)])
filas += [
    ["Bayesiana", f"{cfg(A, 'init')} + {cfg(A, 'iteraciones')} = {len(A['bo'])} evaluaciones",
     f"{cfg(B, 'init')} + {cfg(B, 'iteraciones')} = {len(B['bo'])} evaluaciones"],
    ["Maldición del ganador (k)", cfg(A, "kmaldicion"), cfg(B, "kmaldicion")],
    ["Semillas por evaluación (BO y WF)", cfg(A, "ksemillerio"), cfg(B, "ksemillerio")],
    ["Configuraciones a producción", f"top {cfg(A, 'top_prod')} del WF", f"top {cfg(B, 'top_prod')} del WF"],
    ["Semillas en producción", f"{cfg(A, 'semillas', 'produccion')} por configuración",
     f"{cfg(B, 'semillas', 'produccion')} por configuración"],
    ["Modelos en el ensamble final", str(len(A["prod"])), str(len(B["prod"]))],
]
E.append(KeepTogether([tabla(filas, [5.0, 6.0, 6.0], negrita_col0=True)]))

# ---- ganancias
E.append(Paragraph("Ganancia por mes (walk-forward)", H2))
filas = [["", "202106", "202105", "202104 (BO)", "promedio", "no vistos"]]
for r in (A, B):
    lab = f"{r['nombre']}: " + (f"promedio de los {len(r['eleg'])} elegidos" if len(r["eleg"]) > 1 else "elegido")
    filas.append([lab] + [m(prom_eleg(r, x)) for x in MESES] + [m(gp(r)), m(nv(r))])
filas.append([f"diferencia ({NB.split('_')[0]} − {NA.split('_')[0]})"] +
             [f"<b>{dif(prom_eleg(B, x), prom_eleg(A, x))}</b>" for x in MESES] +
             [f"<b>{dif(gp(B), gp(A))}</b>", f"<b>{dif(nv(B), nv(A))}</b>"])
for r in (A, B):
    c = g_mes(r, "202106")
    mejor = r["wf"].loc[r["wf"][c].idxmax()]
    filas.append([f"{r['nombre']}: mejor candidato en junio (no elegible a posteriori)"] +
                 [m(mejor[g_mes(r, x)]) for x in MESES] +
                 [m(mejor["ganancia_promedio"]), m(mejor["ganancia_promedio_no_vistos"])])
E.append(tabla(filas, [6.2, 2.1, 2.1, 2.2, 2.2, 2.2], resaltar=[3], negrita_col0=False))
E.append(Paragraph("Ganancias en millones, suavizadas como en el script. Las dos últimas filas son solo de "
                   "referencia: elegir mirando junio sería hacer trampa.", PS))
E.append(Spacer(1, 6))
E.append(KeepTogether([graf_meses()]))
rng = {r["nombre"]: (r["wf"][g_mes(r, "202106")].min(), r["wf"][g_mes(r, "202106")].max()) for r in (A, B)}
E.append(Paragraph(
    f"En junio los 10 candidatos de {cod(NA)} van de {m(rng[NA][0])} a {m(rng[NA][1])} M y los de "
    f"{cod(NB)} de {m(rng[NB][0])} a {m(rng[NB][1])} M. Con {n_sem_wf(B)} semillas por punto, "
    f"{cod(NB)} tiene mucho menos ruido entre candidatos.", P_))

# ---- robustez
E.append(Paragraph("Estabilidad de la predicción de 202108 frente a las semillas", H2))
E.append(KeepTogether([graf_robustez()]))
txt = (f"Izquierda: cada punto es un modelo de producción y su % de clientes en común con el ensamble completo "
       f"(los primeros {m(corte, 0)}). Derecha: 100 particiones al azar de las semillas en dos mitades "
       "(estratificadas por configuración); cada punto es cuánto coinciden los dos ensambles.")
if RA["configs"] is not None:
    txt += (f" Entre las {len(A['eleg'])} configuraciones de {cod(NA)}, los ensambles de 10 semillas coinciden "
            f"entre {m(RA['configs'].min() * 100)} y {m(RA['configs'].max() * 100)} %.")
E.append(Paragraph(txt, PS))
E.append(Spacer(1, 4))
filas = [["Mes", f"promedio 10 candidatos {NA.split('_')[0]}", f"promedio 10 candidatos {NB.split('_')[0]}",
          f"% de pares en que gana {NA.split('_')[0]}"]]
for mes in MESES:
    filas.append([mes + (" (BO)" if mes == "202104" else ""), m(A["wf"][g_mes(A, mes)].mean()),
                  m(B["wf"][g_mes(B, mes)].mean()), f"{m(p_gana(mes) * 100, 0)} %"])
E.append(tabla(filas, [3.0, 4.6, 4.6, 4.8]))
E.append(Paragraph("Comparando todos los candidatos del walk-forward, no solo lo elegido: el % de pares es la "
                   "proporción de parejas (candidato de una, candidato de la otra) en que gana la primera.", PS))

# ---- bayesiana
E.append(KeepTogether([Paragraph("Bayesiana", H2), graf_bo()]))
E.append(Paragraph(
    f"Las dos optimizan en 202104 pero no son comparables punto a punto: buscan hiperparámetros distintos y "
    f"{cod(NB)} promedia {cfg(B, 'ksemillerio')} semillas por evaluación. La mejor métrica fue "
    f"{m(A['bo']['metrica'].max())} M en {cod(NA)} y {m(B['bo']['metrica'].max())} M en {cod(NB)}; "
    "esos números son optimistas, porque cada bayesiana eligió mirando ese mismo mes.", P_))

# ---- predicciones
E.append(KeepTogether([Paragraph("Predicciones de 202108 de las dos corridas", H2), graf_solape()]))
E.append(Paragraph(
    f"Correlación de Spearman entre las probabilidades de los {m(len(P), 0)} clientes: {m(rho, 3)}. "
    f"En el corte de {m(corte, 0)} comparten {m(round(sol_corte * corte), 0)} clientes; los "
    f"{m(corte - round(sol_corte * corte), 0)} restantes son los que decide cada modelo por su cuenta.", P_))

# ---- importancia
if A["imp"] is not None and B["imp"] is not None:
    tit_imp = Paragraph("Variables más importantes (Gain, modelo top 1, primera semilla)", H2)
    filas = [["#", NA, "% Gain", NB, "% Gain"]]
    for i in range(12):
        filas.append([i + 1, A["imp"]["Feature"].iloc[i], m(A["imp"]["Gain"].iloc[i] * 100),
                      B["imp"]["Feature"].iloc[i], m(B["imp"]["Gain"].iloc[i] * 100)])
    E.append(KeepTogether([tit_imp, tabla(filas, [0.7, 5.6, 1.6, 5.6, 1.6])]))
    top_b = B["imp"]["Gain"].iloc[0] * 100
    E.append(Paragraph(
        f"En {cod(NB)}, con árboles chicos, una sola variable ({B['imp']['Feature'].iloc[0]}) explica el "
        f"{m(top_b)} % del Gain; en {cod(NA)} el Gain está mucho más repartido. Es otra señal de que son "
        "modelos distintos.", PS))

# ---- tiempos
tit_t = Paragraph("Tiempo de cómputo", H2)
filas = [["Etapa", NA, NB]]
ea, eb = etapas(A), etapas(B)
for nom, x, y in zip(["bayesiana (suma de evaluaciones)", "walk-forward", "producción"], ea, eb):
    filas.append([nom, hm(x), hm(y)])
filas.append(["<b>total</b>", f"<b>{hm(sum(ea))}</b>", f"<b>{hm(sum(eb))}</b>"])
E.append(KeepTogether([tit_t, tabla(filas, [6.0, 5.5, 5.5])]))
E.append(Paragraph("Sin contar la etapa de datos (caché compartida) ni las horas con la VM apagada por "
                   "preemption. Las dos en VMs de 12 vCPU.", PS))

def pie(canv, doc):
    canv.saveState()
    canv.setFont("Helvetica", 7)
    canv.setFillColor(colors.HexColor(TINTA2))
    canv.drawString(2 * cm, 1.2 * cm, f"{NA} vs {NB} · baseline_mejorado.R")
    canv.drawRightString(A4[0] - 2 * cm, 1.2 * cm, f"página {doc.page}")
    canv.restoreState()


doc = SimpleDocTemplate(SALIDA, pagesize=A4, leftMargin=2 * cm, rightMargin=2 * cm,
                        topMargin=1.6 * cm, bottomMargin=1.8 * cm, title=f"{NA} vs {NB}")
doc.build(E, onFirstPage=pie, onLaterPages=pie)
print("PDF:", SALIDA)
