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
        # 2) recebido / glosa / a receber: so com a fonte oficial definida e batendo com o painel
        motivo = None
        for ym in yms:
            if cert[ym].get("recebido") is None:
                motivo = cert[ym].get("recebido_motivo") or "Recebido sem conferência."
                break
        if not motivo and not m.get("exato"):
            do_banco = sum(cert[ym]["recebido"] for ym in yms)
            do_painel = (m.get("kpi") or {}).get("recebido_conv")
            if do_painel is None or abs(do_painel - do_banco) > TOLERANCIA:
                motivo = "O painel calcula o recebido por outra fonte que não a oficial definida no banco."
        if motivo:
            _esconder_recebido(m, motivo)
            resumo["sem_recebido"][chave] = motivo
    return resumo
