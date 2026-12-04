# Plano do Data Warehouse (OLAP) do Indicadores

**Objetivo:** uma base única e confiável. O relatório do Klingo é a única fonte de verdade; o banco o **modela** uma vez, e o site e os painéis só **leem** o resultado.
Nenhum painel refaz a conta de "produzido", "faturado" ou "recebido". Quando duas fontes discordam, o banco **mostra** a discordância (conciliação), nunca a esconde.

## 1. Por que isso é necessário (o que foi achado em 03/12/2026)

| # | Achado | Efeito |
| --- | --- | --- |
| 1 | O #13329 (Controle por Convênio) mudou para **uma linha por guia**, sem "Qtd. Guias". A atualização recusava a cópia nova e o painel seguia com a **cópia de 19/11**, sem aviso. | Aviso falso "relatórios não batem" (+59,5%); Recebido/Glosa/A Receber desatualizados. |
| 2 | No #13329 novo, "A Receber (Saldo)" **não é saldo**: vale `-produzido` nas linhas recebidas e `0` nas demais. | Usar a coluna daria um a receber errado. |
| 3 | No #13295 (Créditos de fatura) os **títulos do Klingo estão deslocados** (148 de 148 linhas): "Valor Bruto" é o **líquido**, "Valor Recebido" é a **soma dos impostos**, e o **bruto** está em `col6`. | O painel Financeiro usa "Valor Recebido" como crédito de convênio (`gerar_financeiro.py`): soma R$ 25 mil em vez de R$ 301 mil líquidos; o aviso "quase nenhum crédito identificado" é falso alarme. |
| 4 | O "Recebido" tem **3 respostas** (#13329, #13374, #13295). | Sem fonte oficial, qualquer total é uma escolha escondida. |
| 5 | #26, #13329, #13328, #13280, #13297 **não têm ID em comum** com o resto (em #13280 e #13297 a coluna "Atendimento" guarda a quantidade). | Só se comparam por convênio/mês/valor, nunca linha a linha. |

## 2. Camadas (schema `dw`, fora da API; só `public.dw_*` é lido, e só por administrador)

```
Klingo ─► fact_relatorio_linha (BRUTO, já existe) ─► dw.stg_*  (TIPADO: nome e tipo certos por coluna; único lugar que sabe "col3 = produzido")
                                                       └► dw.dim_* / dw.fato_*  (MODELO: convênio, data / fatura, guia, marcação)
                                                            └► dw.mart_*  (INDICADORES: cada um definido uma vez)
                                       dw.conciliacao (CONTRATO DE CONFIANÇA)  ·  dw.carga (histórico)  ·  dw.config (decisões)
```

- **Staging** (`stg_producao #26`, `stg_controle #13329`, `stg_aberto #13328`, `stg_fatura #13355`, `stg_guia #13374`, `stg_credito #13295`, `stg_marcacao #13825`, `stg_nps #13697`).
- **Dimensões:** `dim_convenio` (com "SUS CURSO" = Cetrus), `dim_data`.
- **Fatos:** `fato_fatura` (fatura + guias + créditos pelo `Fatura - Id`), `fato_guia`, `fato_marcacao` (marcação → atendimento → guia → fatura, com NPS).
- **Mart:** `mart_faturamento_mes_convenio` (mês de competência × convênio).
- **Carga:** `dw.atualizar()` roda de hora em hora (pg_cron `dw-atualizar`, minuto 20). **Antes** de atualizar, `dw.conferir_layout()` confere os títulos das colunas e a aritmética do #13295; se algo mudou, a carga **para**, grava `falhou_layout` em `dw.carga` e a conciliação fica vermelha. Nunca mais "mantive o que já estava guardado" em silêncio.

## 3. Definições dos indicadores (as únicas válidas)

| Indicador | Definição | Fonte |
| --- | --- | --- |
| **Produzido** | valor dos atendimentos realizados, mês do atendimento, inclui particular | #26 |
| Produzido (conferência) | só convênios, mês da competência | #13329 |
| **Faturado** | faturas não canceladas, mês da *Data Inicial* do período, emitidas desde o início do Klingo (`dw.config.inicio_klingo`) | #13355 |
| **Produzido sem fatura** | `produzido_13329 − faturado` (positivo = falta faturar) | #13329, #13355 |
| **Recebido** | **fonte oficial ainda não definida** (`dw.config.fonte_recebido`). Enquanto vazio: `recebido_a` (#13329), `recebido_b` (#13374), `recebido_c_liquido/bruto` (#13295 atribuído à competência da fatura), lado a lado, e `recebido_status = 'indefinido'` | 3 fontes |
| **Glosa acatada** | glosa que o convênio manteve; sai do a receber. Glosa em recurso continua a receber | #13329 |
| **A receber** | `produzido_13329 − recebido_a − glosa_acatada_a` (**não** usa o "A Receber (Saldo)" do relatório) | #13329 |
| Créditos (valores) | `líquido = col4`, `impostos = col5`, `bruto = col6` do #13295 (títulos do Klingo estão deslocados) | #13295 |

Esperado, não é erro (para o aviso virar justificativa e não alarme): recebido baixo nos meses recentes (convênios pagam em 60–90 dias), fatura vencida dentro do prazo habitual do convênio, produzido do mês corrente ainda sem fatura, particular sem guia, cancelamento para refaturar.

## 4. Conciliação (`public.dw_conciliacao`) — o que o diretor vê

`status`: `ok` · `divergente` · `desatualizado` · `indefinido` · `falhou`.
Verificações: produzido #26 × #13329 por mês (limite `limite_producao_pct`, 2%); recebido nas 3 fontes; rastreio fecha (nenhuma marcação some); guia → fatura existe; crédito → fatura existe;
layout dos relatórios; coleta recente de cada relatório; carga do DW; **cópia guardada de cada aba do painel** (pegaria o #13329 parado em 19/11).
**Regra de apresentação (decisão da clínica, 03/12/2026): nunca mostrar dado sem certeza.** Indicador cuja verificação não está `ok` **não aparece** (vem nulo, com o motivo em `*_motivo`), nem com selo. O site só lê `public.dw_faturamento_publicavel`, que aplica a regra (migration `20261203150000`).

### Primeira carga (03/12/2026): o que a conciliação mostrou
- Produzido #26 × #13329 (só convênios): set +0,04%, nov −0,13%, dez +0,09% → **conciliado**.
- **Outubro: +4,20% (R$ 46,3 mil) divergente de verdade.** O #13329 de outubro está atualizado (visto em 02/12); o #26 é maior em quase todos os convênios (2% a 7%). Leitura de faturista: produção realizada que ainda **não virou guia** (atendido sem guia lançada). Verificar com o faturamento antes de chamar de erro.
- Recebido: as três fontes divergem muito (set: 546 mil / 224 mil / 295 mil líquido) → `indefinido` até a clínica escolher a fonte oficial.
- #13329 no painel: cópia guardada de 19/11 → `desatualizado` (será corrigido quando o PR #85 for publicado e a aba atualizada).
- Rastreio fecha: 25.705 marcações entram e 25.705 saem.

## 5. Fases

| Fase | O que | Estado |
| --- | --- | --- |
| 0 | Painel Controle por Convênio lê o formato novo + alerta de dado velho (PR #85) | feita |
| 1 | Rastreio marcação → fatura (`rastreio_marcacao`) | feita |
| 2 | DW do **Faturamento**: stg, dims, fatos, mart, conciliação, carga com guarda, views admin | **feita nesta entrega** |
| 3 | **Painel Faturamento só mostra o que o DW garante** (`certeza.py` + `public.dw_publicavel_servico`): mês sem certeza vira "dados em verificação" sem nenhum valor; Recebido/Glosa/A Receber somem até a fonte oficial ser definida; o painel confere o próprio cálculo contra o do banco. **Falta:** tela "Confiabilidade" e os cartões de posição de hoje (faturas em aberto / a enviar), que ainda não passam pelo DW | feita (parcial) |
| 4 | **Corrigir o Financeiro** (créditos do #13295: usar `liquido/bruto/impostos` do DW) e os avisos dele | pendente |
| 5 | DW das **Despesas/Financeiro** (#798, #13509, #13505, #13376, #13297) | pendente |
| 6 | DW do **Atendimento/Metas/Cesta/Tempo/NPS** (#13339, #13402, #13404, #13397, #13280, #13697) | pendente |
| 7 | Avisos dos painéis passam a nascer da conciliação + regras de "esperado" (justificativa de faturista) em vez de alarme | pendente |
| 8 | Desligar as contas duplicadas dos geradores Python (cada painel só formata o que o mart entrega) | pendente |

## 6. Decisões pendentes (da clínica)

1. ~~**Fonte oficial do Recebido**~~ **DECIDIDO em 04/12/2026: `c_liquido`** (créditos de fatura #13295, líquido; já gravado em `dw.config`). Mês/convênio sem crédito identificado = R$ 0. Atenção: ele é bem menor que o "Recebido" do #13329 (out: R$ 6 mil contra R$ 52 mil; set: R$ 298 mil contra R$ 546 mil). Glosa e A Receber seguem ocultos (dependem da fonte `a`). Como era: `update dw.config set valor = 'a'|'b'|'c_liquido'|'c_bruto' where chave = 'fonte_recebido'` (e `refresh` na próxima carga). Sugestão técnica: `c_liquido`, porque é o crédito identificado em fatura, amarrado ao ID da fatura; mas precisa casar com o extrato do banco (#13376).
2. Confirmar com o Klingo/Yotech que o dicionário de colunas do #13295 está deslocado (ou pedir o relatório corrigido).
3. Se o relatório #26 puder ganhar `Guia - Id`/`Atendimento - Id`, o produzido passa a ser rastreável por guia (hoje só por convênio e mês).

## 7. Como operar

- Ver a saúde: `select * from public.dw_conciliacao order by status;` e `select * from public.dw_carga order by id desc limit 5;`.
- Carga manual: `select dw.atualizar();` (leva alguns minutos; roda sozinha de hora em hora).
- **Relatório novo:** criar `dw.stg_<nome>` (nome e tipo certos, `dw.rid('<id>')` para o Postgres ler só aquele relatório), acrescentar as colunas em `dw.conferir_layout()` e a verificação em `dw.conciliacao`.
- **Klingo mudou um relatório:** a carga para (`falhou_layout` em `dw.carga`) e a conciliação mostra qual coluna mudou. Ajustar o `stg_*` e a lista de `conferir_layout()`.
- Segurança: o schema `dw` não é exposto pela API; as views `public.dw_*` filtram `is_admin()`. O advisor do Supabase pode listar essas views como "security definer": é intencional (o filtro `is_admin()` faz o papel da RLS, que não existe em materialized view).
- Migrations: `20261203130000_dw_base`, `20261203131000_dw_stg`, `20261203133000_dw_modelo_mart_conciliacao` (a camada de rastreio anterior segue em `20261203120000`).
