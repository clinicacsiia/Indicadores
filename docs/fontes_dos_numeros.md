# De onde vem cada número

Qual relatório do Klingo alimenta cada painel, e o que distingue os números de nome parecido.
A lista completa de colunas de cada relatório está em `*/relatorios.json`; o que o banco coletou está em `dim_relatorio` e `dim_relatorio_coluna`.

## Relatórios por painel

| Painel | Relatório | Aba | O que é |
|---|---|---|---|
| Faturamento | #26 | Receita Produzida | O que foi realizado (procedimento, médico, paciente pelo **nome**, operadora, valor), pela data do atendimento. Também é a produção do Repasse médico no Despesas. |
| Faturamento | #13329 | Controle por Convênio | Produzido, recebido e glosa por convênio. Desde nov/2026 o Klingo manda uma linha por guia/paciente; a cópia soma por convênio (`agregar_por`). O "A Receber (Saldo)" do relatório não é usado (vem negativo); o saldo é Produzido − Recebido − Glosa Acatada. |
| Faturamento | #13328 | Faturas em Aberto | Faturas não baixadas, por vencimento. **Não traz o saldo (A Receber)**: inclui faturas já recebidas pelo valor bruto. Sem a coluna A Receber completa, o painel não publica saldo vencido nem a vencer. |
| Faturamento | #13355 | Faturas Emitidas | Cada fatura emitida, com status (a enviar, enviada...). |
| Financeiro | #798 | Lançamentos | Receitas e despesas lançadas, pelo vencimento. |
| Financeiro | #13297 | Recebimento Particular | Vendas particulares com taxa e líquido (cartão, Pix, dinheiro), pelo mês do atendimento. |
| Financeiro | #13295 | Créditos de Convênio | Recebimentos de convênio identificados, com glosa e impostos. **Bloqueado desde 03/12/2026**: o Klingo inseriu colunas sem título e os títulos guardados ficaram trocados ("Valor Bruto" traz o líquido, "ISS" o bruto, "Valor Recebido" o total de impostos). O painel só volta a copiar depois que a coleta regravar os títulos e alguém conferir. |
| Despesas | #13505 / #13509 | Despesas / Líquido | Lançamentos de despesa (bruto e líquido), pelo vencimento. |
| Indicadores | #13374 | Guias | Cada guia com situação. **Parado**: passa de 16.000 linhas e não tem filtro de data. |
| Indicadores | #13375 | Glosas e Recursos | **Parado**: o Klingo devolve erro. Glosa total/acatada ficam ocultas. |
| Indicadores | #13376 | Baixas | Cada baixa (pagamento/recebimento). |
| Atendimento | #13402 / #13404 | Atendimentos / Fluxo na Recepção | Atendimentos, espera e duração das etapas. O Tempo lê os mesmos dados. |
| Cesta | #13280 / #13284 / #13285 | Base Cesta / Exames / Procedimentos por Perfil | Paciente e atendimento pelo **Id**. |
| NPS | #13697 | NPS | Notas por marcação. |
| Suprimentos | #13385 / #13387 | Movimentações / Solicitações | Entradas e saídas de estoque; pedidos dos setores. |
| (em teste) | #15045 | — | Relatório novo do faturamento: uma linha por fatura recebida, com Convênio, Fatura, Nº NF, Data do Recebimento, Valor Bruto, Glosa, **Glosa Recuperada, Glosa Definitiva, Saldo de Glosa**, ISS, IR, PIS, COFINS, CSLL, Total de Impostos e Valor Líquido. Títulos completos e corretos. Em descoberta desde 03/12/2026 (ainda não alimenta painel). |

## Números de nome parecido

| Nome na tela | Painel | Relatório | Critério de data | Por que difere dos outros |
|---|---|---|---|---|
| Particular na produção | Faturamento | #26 | atendimento | O que foi **realizado** para particulares, pago ou não. |
| Receitas lançadas (particular) / a receber | Financeiro | #798 | vencimento | O que já virou **lançamento** com vencimento no mês (parcelas de cartão caem nos meses seguintes). |
| Taxa de cartão / vendas particulares | Financeiro | #13297 | atendimento | O que foi **recebido** no caixa, com a taxa da maquininha. |
| Recebido dos convênios | Faturamento | #13329 | produção (mês do atendimento) | Quanto da produção daquele mês já foi recebido. |
| Créditos identificados | Financeiro | #13295 | data do crédito | Dinheiro de convênio que **entrou** no mês, de qualquer produção. |
| Faturas em aberto (hoje) | Faturamento | #13328 | situação de hoje | Retrato de **hoje**, não do mês escolhido. Sem a coluna A Receber completa, nenhum bruto é apresentado como saldo. |
| Faturado por emissão · Klingo | Faturamento | #13355 | emissão | Mesma data e seleção de faturas ativas da tela Faturas. Não confundir com produção ou com o funil por competência. |
| Previsão combinada | Financeiro | #798 + #13328 | vencimento | Receitas lançadas mais saldo das faturas. Não é o filtro Em Aberto de Lançamento nem o saldo da aba Faturas. Indisponível enquanto faltar saldo por fatura. |
| Guias A Faturar (AF) | Klingo → Guias | tela operacional | data da guia | O #13374 tem situação, mas não fornece o valor que a tela de Guias soma. A diferença entre produzido e faturado no site não substitui esse número. |

## Horário

- Painéis (Vercel): `TZ=BRT3` (UTC−3) em `portal_nuvem.py`; "hoje" é o dia de Brasília.
- Coleta (Edge Function `sync-relatorios-dw`): o dia de hoje é calculado em `America/Sao_Paulo`.
- Banco: datas de controle (`criado_em`, `finished_at`) em UTC; a tela converte.

## Conferências automáticas

- A coleta recusa a resposta do Klingo quando o número de linhas recebido difere do anunciado (`result.rows`), e o período fica para a próxima rodada
  (no código desde 03/12/2026; vale depois de publicar a função: `supabase functions deploy sync-relatorios-dw`).
- A coleta pede um mês (ou um dia) por vez; um período nunca atravessa a virada do ano.
- Relatórios diários (#13404, #13339, #13397): os últimos 7 dias são coletados de novo uma vez por dia, para as correções feitas no
  Klingo chegarem também a eles (o #13402, mensal, já era refeito a cada 5 h). Painéis: o cron diário atualiza todos no mesmo ciclo.
- Coluna exigida que some do relatório: a cópia é recusada e vira aviso.
- Coluna sem título: a cópia é recusada (as chaves podem ter mudado de lugar), a menos que o relatório esteja marcado como
  conferido (`colunas_sem_titulo_conferidas` no `relatorios.json`; hoje só o #13297).
- Créditos de Convênio: mês em que "Total de Impostos" ≠ ISS + IR + PIS + COFINS + CSLL sai do painel, com alerta crítico.
- Painel com dados de mais de 2 dias: aviso vermelho no topo, com a data e a idade dos dados.
