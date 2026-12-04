"""Regra da clinica: NUNCA mostrar numero de que nao se tenha certeza.

O banco (dw.faturamento_publicavel, lida pela view public.dw_publicavel_servico) entrega cada indicador por mes ja com a decisao:
valor quando a conciliacao dele esta 'ok', NULL + motivo quando nao esta. Este modulo leva essa decisao para a pagina:

- mes sem certeza no PRODUZIDO (relatorios nao conferem, anterior ao Klingo, coleta velha) -> o mes inteiro vira um aviso "em verificacao",
  sem nenhum valor (a pagina nao recebe os numeros: eles sao apagados do JSON, nao apenas escondidos);
- RECEBIDO / GLOSA / A RECEBER sem certeza (fonte oficial nao definida, ou o painel calcula diferente do banco) -> somem desses blocos;
- se o banco nao puder ser lido, NADA e mostrado (sem verificacao nao ha certeza).

Alem da decisao do banco, o proprio painel confere: o numero que ele calcula tem de bater com o do banco (tolerancia de centavos);
se divergir, o indicador e escondido e o motivo diz isso. So vale na nuvem (onde o banco existe); no modo local nao ha com o que conferir.
"""
from __future__ import annotations

import armazenamento as arm
import guia_pendencias as gp

TOLERANCIA = 0.05          # R$: diferenca de arredondamento entre o calculo do painel e o do banco
NAO_LIDO = "Verificação indisponível no momento: o banco não respondeu, então nenhum número é exibido."
ANTES_KLINGO = "Período anterior ao Klingo (sistema novo desde 01/09/2026): os dados do sistema antigo não foram carregados."

# chaves que o JS usa para navegar e rotular: ficam intactas num mes bloqueado
MANTER = {"rotulo", "fechado", "periodo", "n_meses", "n_dias", "exato", "meses_do_periodo", "chave_anterior", "ym_ant"}


def _chave_conv(nome) -> str:
    """Mesma chave de convenio nos dois lados (o painel e o banco escrevem o nome com caixa e espacos diferentes)."""
    return " ".join(str(nome or "").upper().split())


def carregar() -> dict | None:
    """{mes 'AAAA-MM': {produzido, faturado, recebido, glosa_acatada, a_receber, <x>_motivo}} somando os convenios do mes.
    Um indicador e None se QUALQUER convenio do mes vier sem certeza. None (tudo) se o banco nao puder ser lido."""
    try:
        linhas = arm._paginado("/rest/v1/dw_publicavel_servico", {"select": "*", "order": "mes.asc,convenio.asc"}, 1000)
    except Exception:
        return None
    por_mes: dict[str, dict] = {}
    for r in linhas:
        m = por_mes.setdefault(r["mes"], {})
        m.setdefault("recebido_por_convenio", {})[_chave_conv(r.get("convenio"))] = r.get("recebido")
        for ind in ("produzido", "faturado", "recebido", "glosa_acatada", "a_receber"):
            v = r.get(ind)
            if ind not in m:
                m[ind] = 0.0
            if v is None or m[ind] is None:
                m[ind] = None
                chave_motivo = "a_receber_motivo" if ind == "glosa_acatada" else ind + "_motivo"
                m.setdefault(ind + "_motivo", r.get(chave_motivo))
            else:
                m[ind] += float(v)
    return por_mes


def _meses_do(chave: str, m: dict) -> list[str]:
    return list(m.get("meses_do_periodo") or [chave])


def _zerar(v):
    """Apaga todos os valores de um dict (mantem a forma, para o JS nao quebrar)."""
    if isinstance(v, bool):
        return False
    if isinstance(v, dict):
        return {k: _zerar(x) for k, x in v.items()}
    if isinstance(v, list):
        return []
    return None


def _bloquear(m: dict, motivo: str, chave: str = "") -> dict:
    novo = {k: (v if k in MANTER else _zerar(v)) for k, v in m.items()}
    novo.update(bloqueado=motivo, tem_dados=False, tem_ant=False)
    novo["alertas"] = gp.anotar("faturamento", [{"nivel": "atencao", "titulo": f"Dados em verificação: {m.get('rotulo') or ''}".strip(),
                                                "texto": f"Nenhum valor é exibido para este período. {motivo}"}], chave)
    return novo


TITULOS_RECEBIDO = ("Quase nada de convênio aparece como recebido", "Glosa registrada")


def _esconder_recebido(m: dict, motivo: str) -> None:
    kpi = m.get("kpi") or {}
    for k in ("recebido_conv", "glosa", "ref_rec"):
        if k in kpi:
            kpi[k] = None
    for c in m.get("convenios") or []:
        c["recebido"] = c["glosa"] = c["saldo"] = None
    f = m.get("funil_ref") or {}
    f["recebido"] = None
    for c in f.get("por_convenio") or []:
        if "recebido" in c:
            c["recebido"] = None
    m["alertas"] = [a for a in m.get("alertas", []) if a.get("titulo") not in TITULOS_RECEBIDO]
    m["sem_recebido"] = motivo


def _esconder_glosa(m: dict, motivo: str) -> None:
    kpi = m.get("kpi") or {}
    if "glosa" in kpi:
        kpi["glosa"] = None
    for c in m.get("convenios") or []:
        c["glosa"] = c["saldo"] = None
    m["alertas"] = [a for a in m.get("alertas", []) if a.get("titulo") not in TITULOS_RECEBIDO]
    m["sem_glosa"] = motivo


def _usar_recebido_do_banco(m: dict, cert: dict, ym: str) -> None:
    """Troca o recebido que o painel calculou (Controle por Convenio) pelo da fonte oficial (banco). Mes aberto: a referencia e o mes anterior."""
    por_conv = (cert.get(ym) or {}).get("recebido_por_convenio", {})
    kpi = m.get("kpi") or {}
    kpi["recebido_conv"] = cert[ym]["recebido"]
    ref = kpi.get("ref_ym") or ym
    if ref != ym and (ref not in cert or cert[ref].get("produzido") is None):   # mes de referencia (o anterior, num mes aberto) sem certeza no produzido
        f = m.get("funil_ref") or {}
        f.update(tem=False, produzido=None, faturado=None, enviado=None, recebido=None, por_convenio=[])
    if ref in cert and cert[ref].get("recebido") is not None and (ref == ym or cert[ref].get("produzido") is not None):
        kpi["ref_rec"] = cert[ref]["recebido"]
    else:
        kpi["ref_rec"] = None
        m["sem_recebido_ref"] = True
    for c in m.get("convenios") or []:
        c["recebido"] = por_conv.get(_chave_conv(c.get("nome")), 0.0) or 0.0
    f = m.get("funil_ref") or {}
    fref = cert.get(f.get("ym") or ref) or {}
    pc_ref = fref.get("recebido_por_convenio", {})
    if "recebido" in f:
        f["recebido"] = fref.get("recebido")
    for c in f.get("por_convenio") or []:
        if "recebido" in c:
            c["recebido"] = pc_ref.get(_chave_conv(c.get("nome")), 0.0) or 0.0
    m["alertas"] = [a for a in m.get("alertas", []) if a.get("titulo") != TITULOS_RECEBIDO[0]]   # o aviso de "quase nada recebido" media o #13329
    m["recebido_fonte"] = "Créditos identificados em faturas (líquido, relatório Créditos de fatura do Klingo)"


def aplicar(meses: dict, cert: dict | None) -> dict:
    """Aplica a regra a todos os meses/periodos de `meses` (muda o dict). Devolve um resumo do que foi escondido (para log e teste)."""
    resumo = {"bloqueados": {}, "sem_recebido": {}}
    for chave, m in list(meses.items()):
        yms = _meses_do(chave, m)
        if cert is None:
            meses[chave] = _bloquear(m, NAO_LIDO, chave)
            resumo["bloqueados"][chave] = NAO_LIDO
            continue
        # 1) produzido: todo mes do periodo precisa ter certeza
        motivo = None
        for ym in yms:
            c = cert.get(ym)
            if c is None:
                motivo = ANTES_KLINGO if ym < min(cert) else "Mês sem conferência no banco."
            elif c.get("produzido") is None:
                motivo = c.get("produzido_motivo") or "Produzido sem conferência."
            if motivo:
                break
        if not motivo and not m.get("exato"):   # periodo de dias exatos: o banco so tem o mes inteiro, nao ha o que comparar
            do_banco = sum(cert[ym]["produzido"] for ym in yms)
            do_painel = (m.get("kpi") or {}).get("receita")
            if do_painel is not None and abs(do_painel - do_banco) > TOLERANCIA:
                motivo = "O painel e o banco calculam produzidos diferentes para este período; nada é exibido até serem conferidos."
        if motivo:
            meses[chave] = _bloquear(m, motivo, chave)
            resumo["bloqueados"][chave] = motivo
            continue
        # 2) recebido: vem do BANCO (fonte oficial definida pela clinica em dw.config), nunca do calculo proprio do painel.
        #    Glosa e a receber dependem do Controle por Convenio (fonte "a") e ficam escondidos enquanto a fonte oficial for outra.
        motivo = None
        if m.get("periodo"):
            motivo = "O recebido é exibido por mês; selecione um mês para vê-lo."
        else:
            c = cert[yms[0]]
            if c.get("recebido") is None:
                motivo = c.get("recebido_motivo") or "Recebido sem conferência."
        if motivo:
            _esconder_recebido(m, motivo)
            resumo["sem_recebido"][chave] = motivo
        else:
            _usar_recebido_do_banco(m, cert, yms[0])
        sem_glosa = next((cert[ym].get("a_receber_motivo") or "Glosa e a receber dependem da fonte oficial do recebido." for ym in yms
                          if cert[ym].get("a_receber") is None), None)
        if sem_glosa:
            _esconder_glosa(m, sem_glosa)
    return resumo
