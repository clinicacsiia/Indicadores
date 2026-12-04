"""Regra da clinica: nunca mostrar numero sem certeza (certeza.py + dw.faturamento_publicavel).
Unidade: aplicar() sobre meses inventados. Integracao: a pagina real do Faturamento (dados de mentira) com o banco de mentira dizendo o que e certo,
aberta no Chromium (sem ele, o trecho e pulado)."""
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

RAIZ = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(RAIZ))
sys.path.insert(0, str(RAIZ / "tests"))
import certeza  # noqa: E402
import paineis_de_mentira as pm  # noqa: E402


def mes(receita=1000.0, recebido=300.0, **extra):
    base = {"rotulo": "Setembro/2026", "fechado": True, "tem_dados": True, "tem_ant": True, "ym_ant": "2026-08", "ultimo_registro": "30/09/2026 10:00",
            "kpi": {"receita": receita, "recebido_conv": recebido, "glosa": 10.0, "ref_rec": recebido, "ticket": 5.0},
            "convenios": [{"nome": "AMIL", "produzido": 500.0, "recebido": 100.0, "glosa": 5.0, "saldo": 400.0}],
            "funil_ref": {"tem": True, "produzido": 500.0, "faturado": 400.0, "recebido": 100.0, "por_convenio": [{"nome": "AMIL", "recebido": 100.0}]},
            "pagadores": [{"nome": "AMIL", "valor": 500.0}], "conferencia": {"relatorio26": 1.0}, "dias": [{"d": 1, "v": 10.0}],
            "alertas": [{"nivel": "atencao", "titulo": "Glosa registrada", "texto": "R$ 10"}, {"nivel": "info", "titulo": "Mix de pagadores", "texto": "x"}]}
    base.update(extra)
    return base


def cert_ok(produzido=1000.0, recebido=300.0, por_convenio=None):
    return {"2026-09": {"produzido": produzido, "faturado": 400.0, "recebido": recebido, "glosa_acatada": None, "a_receber": None,
                        "recebido_por_convenio": {"AMIL": 100.0} if por_convenio is None else por_convenio,
                        "recebido_motivo": "Fonte oficial do recebido ainda não definida pela clínica",
                        "a_receber_motivo": "Depende da fonte oficial do recebido e do Controle por Convênio atualizado"}}


class AplicarTest(unittest.TestCase):
    def test_banco_ilegivel_esconde_tudo(self):
        meses = {"2026-09": mes()}
        r = certeza.aplicar(meses, None)
        m = meses["2026-09"]
        self.assertIn("2026-09", r["bloqueados"])
        self.assertTrue(m["bloqueado"])
        self.assertIsNone(m["kpi"]["receita"])
        self.assertEqual((m["convenios"], m["pagadores"], m["dias"]), ([], [], []))
        self.assertEqual(m["rotulo"], "Setembro/2026")   # o JS ainda precisa do rotulo para explicar

    def test_mes_sem_certeza_no_produzido_nao_leva_nenhum_numero_na_pagina(self):
        meses = {"2026-10": mes(rotulo="Outubro/2026")}
        cert = cert_ok()
        cert["2026-10"] = {"produzido": None, "produzido_motivo": "Receita Produzida e Controle por Convênio não conferem neste mês", "recebido": None}
        certeza.aplicar(meses, cert)
        txt = json.dumps(meses["2026-10"], ensure_ascii=False)
        self.assertIn("não conferem", txt)
        self.assertNotRegex(re.sub(r"2026|13329", "", txt), r"\d{3,}")   # nenhum valor sobrou (so o ano nos rotulos)

    def test_mes_anterior_ao_klingo_explica_o_sistema_novo(self):
        meses = {"2026-07": mes(rotulo="Julho/2026")}
        certeza.aplicar(meses, cert_ok())
        self.assertIn("anterior ao Klingo", meses["2026-07"]["bloqueado"])

    def test_painel_e_banco_com_produzido_diferente_bloqueia(self):
        meses = {"2026-09": mes(receita=1000.0)}
        certeza.aplicar(meses, cert_ok(produzido=1100.0))
        self.assertIn("diferentes", meses["2026-09"]["bloqueado"])

    def test_recebido_sem_fonte_oficial_some_mas_o_produzido_fica(self):
        meses = {"2026-09": mes()}
        r = certeza.aplicar(meses, cert_ok(recebido=None))
        m = meses["2026-09"]
        self.assertNotIn("bloqueado", m)
        self.assertEqual(m["kpi"]["receita"], 1000.0)
        self.assertIn("fonte oficial", m["sem_recebido"].lower())
        self.assertIsNone(m["kpi"]["recebido_conv"])
        self.assertIsNone(m["convenios"][0]["recebido"])
        self.assertIsNone(m["convenios"][0]["saldo"])
        self.assertIsNone(m["funil_ref"]["recebido"])
        self.assertEqual([a["titulo"] for a in m["alertas"]], ["Mix de pagadores"])   # glosa/recebido nao aparecem
        self.assertIn("2026-09", r["sem_recebido"])

    def test_recebido_vem_do_banco_e_nao_do_calculo_do_painel(self):
        meses = {"2026-09": mes(recebido=300.0)}
        certeza.aplicar(meses, cert_ok(recebido=250.0, por_convenio={"AMIL": 40.0}))
        m = meses["2026-09"]
        self.assertNotIn("sem_recebido", m)
        self.assertEqual(m["kpi"]["recebido_conv"], 250.0)
        self.assertEqual(m["kpi"]["ref_rec"], 250.0)
        self.assertEqual(m["convenios"][0]["recebido"], 40.0)
        self.assertEqual(m["funil_ref"]["recebido"], 250.0)    # o funil tambem usa o banco (mes de referencia = o proprio mes)
        self.assertEqual(m["funil_ref"]["por_convenio"][0]["recebido"], 40.0)
        self.assertIn("Créditos identificados", m["recebido_fonte"])

    def test_convenio_sem_credito_no_mes_e_zero_nao_o_valor_do_controle(self):
        meses = {"2026-09": mes()}
        certeza.aplicar(meses, cert_ok(recebido=0.0, por_convenio={}))
        self.assertEqual(meses["2026-09"]["convenios"][0]["recebido"], 0.0)

    def test_glosa_e_a_receber_ficam_escondidos_sem_a_fonte_do_controle(self):
        meses = {"2026-09": mes()}
        certeza.aplicar(meses, cert_ok())
        m = meses["2026-09"]
        self.assertIn("sem_glosa", m)
        self.assertIsNone(m["convenios"][0]["glosa"])
        self.assertIsNone(m["convenios"][0]["saldo"])
        self.assertIsNone(m["kpi"]["glosa"])

    def test_mes_aberto_com_referencia_sem_certeza_nao_mostra_o_funil_nem_o_recebido_dela(self):
        meses = {"2026-12": mes(rotulo="Dezembro/2026", kpi={"receita": 1000.0, "recebido_conv": 0.0, "glosa": 0.0, "ref_rec": 5.0, "ref_ym": "2026-11"})}
        cert = {"2026-12": {"produzido": 1000.0, "recebido": 0.0, "recebido_por_convenio": {}, "a_receber": None},
                "2026-11": {"produzido": None, "recebido": 0.0, "recebido_por_convenio": {}, "a_receber": None}}
        certeza.aplicar(meses, cert)
        m = meses["2026-12"]
        self.assertIsNone(m["kpi"]["ref_rec"])
        self.assertFalse(m["funil_ref"]["tem"])

    def test_periodo_com_um_mes_sem_certeza_bloqueia_o_periodo_inteiro(self):
        meses = {"2026-09..2026-10": mes(meses_do_periodo=["2026-09", "2026-10"], periodo=True)}
        cert = cert_ok()
        cert["2026-10"] = {"produzido": None, "produzido_motivo": "não conferem", "recebido": None}
        certeza.aplicar(meses, cert)
        self.assertTrue(meses["2026-09..2026-10"]["bloqueado"])


def _chromium():
    return os.environ.get("CHROMIUM") or ("/opt/pw-browsers/chromium" if Path("/opt/pw-browsers/chromium").exists() else None)


def _dados(html):
    return json.loads(re.search(r'<script id="dados" type="application/json">(.*?)</script>', html, re.S).group(1).replace("<\\/", "</"))


def _abrir(html):
    pasta = Path(tempfile.mkdtemp())
    (pasta / "t.html").write_text(html, encoding="utf-8")
    out = subprocess.run([_chromium(), "--headless", "--no-sandbox", "--disable-gpu", "--virtual-time-budget=8000", "--enable-logging=stderr", "--v=0",
                          "--dump-dom", (pasta / "t.html").as_uri()], capture_output=True, text=True, timeout=300)
    return out.stdout, [l for l in out.stderr.splitlines() if "CONSOLE" in l and "rror" in l]


@unittest.skipUnless(_chromium(), "sem Chromium")
class PaginaTest(unittest.TestCase):
    def gerar(self, cert_de, de=None, ate=None):
        """Pagina do Faturamento com o 'banco' dizendo `cert_de(D_sem_regra)`; a primeira geracao (sem a regra) fornece os numeros do painel."""
        import fonte_banco
        with mock.patch.dict(os.environ, {"PORTAL_ARMAZENAMENTO": "arquivos", "VERCEL": ""}):
            sem = _dados(pm._pagina_generica("faturamento", de, ate))
            cert = cert_de(sem)
            with mock.patch.object(fonte_banco, "ativa", lambda: True), mock.patch.object(certeza, "carregar", lambda: cert):
                return pm._pagina_generica("faturamento", de, ate)

    def test_pagina_com_mes_bloqueado_e_mes_sem_recebido_abre_sem_erro_e_sem_valor(self):
        def cert(sem):
            ms = [k for k, v in sem["meses"].items() if not v.get("periodo")]
            self.assertGreaterEqual(len(ms), 2, ms)
            c = {ms[0]: {"produzido": sem["meses"][ms[0]]["kpi"]["receita"], "recebido": None, "recebido_motivo": "Fonte oficial do recebido ainda não definida pela clínica"}}
            for outro in ms[1:]:
                c[outro] = {"produzido": None, "produzido_motivo": "Receita Produzida e Controle por Convênio não conferem neste mês", "recebido": None}
            return c
        for de, ate in ((None, None), ("2026-09", "2026-09")):
            with self.subTest(periodo=(de, ate)):
                html = self.gerar(cert, de, ate)
                d = _dados(html)
                bloq = [k for k, v in d["meses"].items() if v.get("bloqueado")]
                self.assertTrue(bloq, "algum mes deveria ter sido bloqueado")
                for k in bloq:
                    self.assertNotRegex(json.dumps(d["meses"][k]["kpi"]), r"\d")
                dom, erros = _abrir(html)
                self.assertEqual(erros, [])
                corpo = re.search(r'<main id="conteudo">(.*?)</main>', dom, re.S).group(1)
                self.assertNotRegex(corpo, r"undefined|NaN|\[object")
                if d["mes_padrao"] in bloq:
                    self.assertIn("dados em verificação", corpo)
                    self.assertNotRegex(re.sub(r"<[^>]+>", " ", corpo), r"R\$\s*\d")   # nenhum valor em R$ na tela do mes bloqueado
                else:
                    self.assertIn("Em verificação", corpo)    # KPI do recebido


if __name__ == "__main__":
    unittest.main()
