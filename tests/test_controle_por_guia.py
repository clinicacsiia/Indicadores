"""Relatorio 13329 (Controle por Convenio) no formato novo do Klingo: uma linha por guia -> uma linha por convenio.
E o alerta de aba com dado velho (copia guardada que a atualizacao recusou)."""
import sys
import unittest
from datetime import date, datetime
from pathlib import Path

import pandas as pd

RAIZ = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(RAIZ))
sys.path.insert(0, str(RAIZ / "Faturamento"))
import klingo_relatorios as k  # noqa: E402
import gerar_faturamento as gf  # noqa: E402

REL = {"agregar_por": "Convênio", "numeros": ["Produzido", "Recebido", "Glosa", "Glosa Acatada", "A Receber (Saldo)"]}
AGORA = datetime(2026, 12, 3, 10, 0)


def guia(conv, prod, rec=None, glosa=None, acatada=None, saldo=None):
    return {"Convênio": conv, "Produzido": str(prod), "Recebido": None if rec is None else str(rec), "Glosa": None if glosa is None else str(glosa),
            "Glosa Acatada": None if acatada is None else str(acatada), "A Receber (Saldo)": None if saldo is None else str(saldo)}


class AgregarTest(unittest.TestCase):
    def test_soma_por_convenio_e_ignora_o_saldo_do_relatorio(self):
        brutas = [guia("AMIL", 100, rec=100, saldo=-100),      # paga: o Klingo manda saldo = -produzido (nao e saldo)
                  guia("AMIL", 50, saldo=0),                    # nao paga: saldo 0 no Klingo, mas ainda e a receber
                  guia("AMIL", 80, rec=30, glosa=50, acatada=0, saldo=-80),   # glosa em recurso: segue a receber
                  guia("SUS", 40, rec=0, glosa=10, acatada=10, saldo=0)]       # glosa acatada: sai do a receber
        linhas = k.converter({**REL, "id": 13329}, brutas, "2026-11", AGORA)
        por = {r["Convênio"]: r for r in linhas}
        self.assertEqual(len(linhas), 2)
        a = por["AMIL"]
        self.assertEqual((a["Qtd. Guias"], a["Produzido"], a["Recebido"], a["Glosa"]), (3, 230.0, 130.0, 50.0))
        self.assertEqual(a["A Receber (Saldo)"], 100.0)    # 230 - 130 - 0 acatada (e NAO o -180 que o relatorio somaria)
        s = por["SUS"]
        self.assertEqual((s["Produzido"], s["Recebido"], s["Glosa Acatada"]), (40.0, 0.0, 10.0))
        self.assertEqual(s["A Receber (Saldo)"], 30.0)
        self.assertEqual((a[k.COL_MES], a[k.COL_EM]), ("2026-11", AGORA))

    def test_total_produzido_nao_muda_ao_agregar(self):
        brutas = [guia("A", 10.10), guia("B", 20.20), guia("A", 30.30), guia(None, 5)]
        linhas = k.converter({**REL, "id": 13329}, brutas, "2026-11", AGORA)
        self.assertAlmostEqual(sum(r["Produzido"] for r in linhas), 65.60, places=2)
        self.assertIn("(sem convênio)", {r["Convênio"] for r in linhas})

    def test_formato_antigo_ja_agrupado_passa_direto(self):
        antigo = [{"Convênio": "AMIL", "Qtd. Guias": "7", "Produzido": "100", "Recebido": "10", "Glosa": "0", "Glosa Acatada": "0", "A Receber (Saldo)": "90"}]
        linhas = k.converter({**REL, "numeros": [*REL["numeros"], "Qtd. Guias"], "id": 13329}, antigo, "2026-11", AGORA)
        self.assertEqual(len(linhas), 1)
        self.assertEqual(linhas[0]["Qtd. Guias"], 7)


class DadoVelhoTest(unittest.TestCase):
    def abas(self, atualizado_ctrl):
        def df(em):
            return pd.DataFrame({"x": [1], k.COL_EM: [em]})
        return {gf.ABA_PROD: df(datetime(2026, 12, 3, 1)), gf.ABA_CTRL: df(atualizado_ctrl),
                gf.ABA_ABERTO: df(datetime(2026, 12, 3, 1)), gf.ABA_FAT: df(datetime(2026, 12, 3, 1))}

    def test_aba_com_copia_de_duas_semanas_gera_alerta_critico(self):
        a = gf.dados_velhos(self.abas(datetime(2026, 11, 19, 15)), date(2026, 12, 3))
        self.assertEqual(len(a), 1)
        self.assertEqual(a[0]["nivel"], "critico")
        self.assertIn("Controle por Convênio", a[0]["titulo"])
        self.assertIn("19/11/2026", a[0]["texto"])

    def test_abas_em_dia_nao_geram_alerta(self):
        self.assertEqual(gf.dados_velhos(self.abas(datetime(2026, 12, 2, 20)), date(2026, 12, 3)), [])


if __name__ == "__main__":
    unittest.main()
