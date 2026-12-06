"""Correcoes da conferencia painel x Klingo (dez/2026).

- #13329 Controle por Convenio no formato novo (uma linha por paciente, sem Qtd. Guias): o painel soma por convenio.
- Faturas em aberto: sem a coluna "A Receber" no #13328 nenhum saldo é publicado (o relatorio inclui faturas ja recebidas pelo valor bruto).
- Despesas: o Repasse medico usa a Receita Produzida do Faturamento (uma copia so).
"""
import os
import sys
import unittest
from datetime import date
from pathlib import Path
from unittest import mock

import pandas as pd

RAIZ = Path(__file__).resolve().parent.parent
for pasta in ("", "Faturamento", "Financeiro", "Despesas", "Acompanhamento de META"):
    sys.path.insert(0, str(RAIZ / pasta) if pasta else str(RAIZ))

import gerar_faturamento as gf  # noqa: E402
import gerar_financeiro as gfin  # noqa: E402
import klingo_relatorios as k  # noqa: E402

HOJE = date(2026, 12, 2)


def controle_novo() -> pd.DataFrame:
    """Formato de nov/2026: uma linha por paciente, saldo negativo que nao confere."""
    linhas = [
        ("2026-11", "AMIL", "Ana", 1000.0, 100.0, 10.0, -50.0),
        ("2026-11", "AMIL", "Bia", 500.0, None, None, -20.0),
        ("2026-11", "CASSI", "Caio", 300.0, None, None, None),
        ("2026-10", "AMIL", "Davi", 700.0, 700.0, None, 0.0),
    ]
    return pd.DataFrame([{k.COL_MES: m, "Convênio": c, "Paciente - Nome": p, "Profissional - Id": 1, "Produzido": pr, "Recebido": r,
                          "Glosa": g, "Glosa Acatada": None, "A Receber (Saldo)": s, "Procedimento - Motivo Glosa - Nome": None}
                         for m, c, p, pr, r, g, s in linhas])


class ControlePorConvenioTest(unittest.TestCase):
    def test_formato_novo_vira_uma_linha_por_convenio_e_mes(self):
        c = gf.consolidar_controle(controle_novo())
        self.assertEqual(len(c), 3)
        amil = c[(c[k.COL_MES] == "2026-11") & (c["Convênio"] == "AMIL")].iloc[0]
        self.assertEqual(amil["Produzido"], 1500.0)
        self.assertEqual(amil["Recebido"], 100.0)
        self.assertEqual(amil["Glosa"], 10.0)
        self.assertTrue(pd.isna(amil["Qtd. Guias"]))          # o relatorio nao traz mais a quantidade de guias
        self.assertTrue(pd.isna(amil["A Receber (Saldo)"]))   # o saldo do formato novo vem negativo: nao entra
        self.assertTrue(pd.isna(c[c["Convênio"] == "CASSI"].iloc[0]["Recebido"]))   # sem recebido continua vazio, nao vira zero

    def test_formato_antigo_fica_igual(self):
        antigo = pd.DataFrame([{k.COL_MES: "2026-10", "Convênio": "AMIL", "Qtd. Guias": 3, "Produzido": 10.0, "Recebido": 1.0, "Glosa": None,
                                "Glosa Acatada": None, "A Receber (Saldo)": 9.0}])
        self.assertIs(gf.consolidar_controle(antigo), antigo)

    def test_funil_usa_o_produzido_e_o_recebido_somados(self):
        f = gf.montar_funil("2026-11", pd.DataFrame(), controle_novo().query(f"`{k.COL_MES}` == '2026-11'"))
        self.assertEqual(f["produzido"], 1800.0)
        self.assertEqual(f["recebido"], 100.0)
        amil = next(x for x in f["por_convenio"] if x["nome"] == "AMIL")
        self.assertIsNone(amil["guias"])

    def test_relatorio_nao_exige_mais_qtd_guias(self):
        rel = next(r for r in k.ler_definicao(RAIZ / "Faturamento")["relatorios"] if r["id"] == 13329)
        self.assertNotIn("Qtd. Guias", k.colunas_exigidas(rel))   # exigir a coluna travava a copia desde 19/11


def aberto(com_saldo: bool) -> pd.DataFrame:
    linhas = [
        {"Fatura": 1, "Convênio": "AMIL", "Data da Fatura": pd.Timestamp("2026-09-01"), "Vencimento": pd.Timestamp("2026-10-01"), "Nº do Lote": "1", "Valor Bruto": 1000.0},
        {"Fatura": 2, "Convênio": "AMIL", "Data da Fatura": pd.Timestamp("2026-09-01"), "Vencimento": pd.Timestamp("2026-11-01"), "Nº do Lote": "2", "Valor Bruto": 500.0},
        {"Fatura": 3, "Convênio": "CASSI", "Data da Fatura": pd.Timestamp("2026-11-01"), "Vencimento": pd.Timestamp("2026-12-20"), "Nº do Lote": "3", "Valor Bruto": 300.0},
    ]
    if com_saldo:   # a 1 ja foi recebida (saldo 0), a 2 foi recebida em parte
        for linha, saldo in zip(linhas, (0.0, 200.0, 300.0)):
            linha["A Receber"] = saldo
    return pd.DataFrame(linhas)


class FaturasEmAbertoTest(unittest.TestCase):
    def test_sem_a_receber_o_bruto_nunca_e_somado(self):
        a = gf.montar_aberto(aberto(False), HOJE)
        self.assertFalse(a["tem_saldo"])
        self.assertEqual(a["vencido_qtd"], 0)
        self.assertEqual(a["vencido_valor"], 0.0)
        self.assertEqual(a["a_vencer_valor"], 0.0)
        self.assertEqual(a["total"], 0.0)

    def test_com_a_receber_soma_o_saldo(self):
        a = gf.montar_aberto(aberto(True), HOJE)
        self.assertTrue(a["tem_saldo"])
        self.assertEqual(a["vencido_valor"], 200.0)    # a recebida (saldo 0) sai; a parcial entra pelo saldo
        self.assertEqual(a["vencido_qtd"], 1)
        self.assertEqual(a["total"], 500.0)

    def test_sem_nenhuma_fatura_a_vencer_nao_quebra(self):
        a = gf.montar_aberto(aberto(False).iloc[:2], HOJE)
        self.assertEqual(a["qtd"], 0)


    def test_saldo_parcial_do_relatorio_nao_publica_subtotal(self):
        dados = aberto(True)
        dados.loc[1, "A Receber"] = None
        a = gf.montar_aberto(dados, HOJE)
        self.assertFalse(a["tem_saldo"])
        self.assertEqual(a["qtd"], 0)

    def test_financeiro_distingue_saldo_indisponivel_de_zero(self):
        ym = "2026-12"
        desp = pd.DataFrame({"_ym": [ym], "Valor": [30.]})
        rec = pd.DataFrame({"_ym": [ym], "Valor": [20.]})
        x = gfin.totais_do_mes(ym, desp, rec, gfin.faturas_convenio_por_mes(None))
        self.assertEqual(x["lancadas"], 20.)
        self.assertIsNone(x["receber"])
        self.assertIsNone(x["saldo"])
        self.assertEqual(gfin.totais_do_mes(ym, desp, rec, {})["saldo"], -10.)


class FaturasPorEmissaoTest(unittest.TestCase):
    def setUp(self):
        self.periodo = gf.pc.Periodo("2026-12", "2026-12")
        self.faturas = pd.DataFrame({
            k.COL_MES: ["2026-12"] * 4,
            "Fatura - Id": ["10", "11", "12", "13"],
            "Fatura - Data de Emissão": pd.to_datetime(["2026-12-01", "2026-12-02", "2026-12-02", "2026-12-03"]),
            "Fatura - Data Inicial": pd.to_datetime(["2026-11-01"] * 4),
            "Fatura - Status": ["A Enviar", "Aguardando Protocolo", "Cancelada", "Enviada"],
            "Fatura - Valor": [1.23, 4.56, None, 999.99],
        })

    def test_data_de_emissao_status_ativos_e_corte_hoje(self):
        self.assertEqual(gf.faturas_por_emissao(self.faturas, self.periodo, HOJE), {"valor": 5.79, "qtd": 2})
        dia = gf.pc.Periodo("2026-12-02", "2026-12-02")
        self.assertEqual(gf.faturas_por_emissao(self.faturas, dia, HOJE), {"valor": 4.56, "qtd": 1})

    def test_fatura_incompleta_ou_duplicada_nao_vira_total(self):
        for col, valor in (("Fatura - Valor", None), ("Fatura - Id", "11"), ("Fatura - Status", "Status inesperado")):
            with self.subTest(col=col):
                dados = self.faturas.copy()
                dados.loc[0, col] = valor
                self.assertIsNone(gf.faturas_por_emissao(dados, self.periodo, HOJE))
        sem_novembro = gf.pc.Periodo("2026-11", "2026-12")
        self.assertIsNone(gf.faturas_por_emissao(self.faturas, sem_novembro, HOJE))


class DespesasUsaProducaoDoFaturamentoTest(unittest.TestCase):
    def test_repasse_le_a_receita_produzida_do_faturamento(self):
        import gerar_despesas as gd
        prod = pd.DataFrame([{"Data": pd.Timestamp("2026-12-01 09:00"), "Médico": "FULANO"}])
        lidos = []

        def carregar(pasta):
            lidos.append(Path(pasta).name)
            return {"Receita Produzida": prod} if Path(pasta).name == "Faturamento" else {}
        with mock.patch.dict(os.environ, {"PORTAL_ARMAZENAMENTO": "arquivos", "VERCEL": ""}), mock.patch.object(gd.k, "carregar", carregar):
            self.assertIs(gd.producao_do_faturamento(), prod)
        self.assertEqual(lidos, ["Faturamento"])
        self.assertNotIn(26, [r["id"] for r in k.ler_definicao(RAIZ / "Despesas")["relatorios"]])   # nao ha mais copia propria do #26


class OrdemDoCronTest(unittest.TestCase):
    def test_nunca_atualizado_primeiro_depois_o_mais_antigo(self):
        import portal_nuvem as pn
        from datetime import datetime, timezone
        quando = {"a": datetime(2026, 12, 1, tzinfo=timezone.utc), "b": None, "c": datetime(2026, 11, 1, tzinfo=timezone.utc), "d": None}
        with mock.patch.object(pn.arm, "ultima_atualizacao", quando.get):
            self.assertEqual(pn.ordem_do_cron(["a", "b", "c", "d"]), ["b", "d", "c", "a"])

    def test_sem_banco_fica_a_ordem_original(self):
        import portal_nuvem as pn

        def falha(_):
            raise OSError("sem rede")
        with mock.patch.object(pn.arm, "ultima_atualizacao", falha):
            self.assertEqual(pn.ordem_do_cron(["a", "b"]), ["a", "b"])


class CreditosComColunasTrocadasTest(unittest.TestCase):
    """Fatura 20 (PROMEDICA, 24/11/2026): bruto 180,20, impostos 16,49 (ISS 5,41 IR 2,70 PIS 1,17 COFINS 5,41 CSLL 1,80), liquido 163,71."""

    def linha(self, mes, trocada):
        if trocada:   # como o #13295 ficou no banco: titulos velhos sobre as colunas novas
            v = {"Valor Bruto": 163.71, "Valor Recebido": 16.49, "ISS": 180.20, "IR": 5.41, "PIS": 2.70, "COFINS": 1.17, "CSLL": 5.41,
                 "Total de Impostos": 1.80, "Valor Líquido": 16.49, "Glosa (calculada)": 163.71}
        else:
            v = {"Valor Bruto": 180.20, "Valor Recebido": 180.20, "ISS": 5.41, "IR": 2.70, "PIS": 1.17, "COFINS": 5.41, "CSLL": 1.80,
                 "Total de Impostos": 16.49, "Valor Líquido": 163.71, "Glosa (calculada)": 0.0}
        return {k.COL_MES: mes, "Convênio": "PROMEDICA", "Data do Recebimento": pd.Timestamp(f"{mes}-24"), **v}

    def test_mes_com_colunas_trocadas_sai_e_os_outros_ficam(self):
        sys.path.insert(0, str(RAIZ / "Financeiro"))
        import gerar_financeiro as gfin
        cred = pd.DataFrame([self.linha("2026-10", False), self.linha("2026-11", True), self.linha("2026-11", True)])
        ok, ruins = gfin.creditos_conferidos(cred)
        self.assertEqual(ruins, ["2026-11"])
        self.assertEqual(list(ok[k.COL_MES]), ["2026-10"])


if __name__ == "__main__":
    unittest.main()
