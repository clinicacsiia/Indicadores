-- DW camada 2: staging TIPADO. Uma materialized view por relatório, com o nome de verdade de cada coluna e o tipo certo.
-- É o ÚNICO lugar que sabe que "col3 = produzido". Criadas "with no data": quem popula é dw.atualizar() (ver 20261203133000), que antes confere o layout.
-- `rep` = quantas vezes o Klingo devolveu a mesma linha (somas multiplicam por ela; contagem de IDs não).

-- #26 Receita Produzida (o que foi REALIZADO, por centro de resultado). Competência = mês da Data do atendimento.
create materialized view if not exists dw.stg_producao as
select v.periodo, dw.dt(v.linha->>'Data') as data, v.linha->>'Paciente' as paciente, dw.conv(v.linha->>'st_operadora') as convenio,
       v.linha->>'Categoria' as categoria, v.linha->>'nome_procedimento' as procedimento, v.linha->>'Unidade' as unidade,
       v.linha->>'medico' as profissional, dw.num(v.linha->>'Quantidade') as quantidade, dw.num(v.linha->>'Valor') as valor, v.repeticoes as rep
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('26')
with no data;

-- #13329 Controle de Produção por Convênio (formato novo, uma linha por guia/procedimento). Competência = periodo.
-- ATENÇÃO: "saldo_relatorio" NÃO é saldo (vale -produzido nas linhas recebidas e 0 nas demais): não usar. O a receber é calculado no mart.
create materialized view if not exists dw.stg_controle as
select v.periodo, v.linha->>'col0' as paciente, v.linha->>'col1' as profissional_id, dw.conv(v.linha->>'col2') as convenio,
       dw.num(v.linha->>'col3') as produzido, dw.num(v.linha->>'col4') as recebido, dw.num(v.linha->>'col5') as glosa,
       dw.num(v.linha->>'col6') as glosa_acatada, dw.num(v.linha->>'col7') as saldo_relatorio, v.linha->>'col8' as motivo_glosa, v.repeticoes as rep
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('13329')
with no data;

-- #13328 Faturas Não Baixadas (posição de HOJE por vencimento). "Nº do Lote" NÃO é o Fatura - Id (6 de 903 casam): ligar por convênio + valor, nunca por ID.
create materialized view if not exists dw.stg_aberto as
select v.periodo, dw.conv(v.linha->>'col1') as convenio, dw.dt(v.linha->>'col2') as data_fatura, dw.dt(v.linha->>'col3') as vencimento,
       v.linha->>'col4' as lote, dw.num(v.linha->>'col5') as valor_bruto, v.repeticoes as rep
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('13328')
with no data;

-- #13355 Faturas emitidas (uma linha por fatura). Competência = mês da Data Inicial do período faturado.
create materialized view if not exists dw.stg_fatura as
select v.periodo, nullif(v.linha->>'col6','') as fatura_id, dw.dt(v.linha->>'col0') as emissao, dw.dt(v.linha->>'col1') as envio,
       dw.dt(v.linha->>'col2') as vencimento, dw.dt(v.linha->>'col3') as data_fim, dw.dt(v.linha->>'col4') as data_inicial,
       v.linha->>'col5' as protocolo, v.linha->>'col7' as status, v.linha->>'col9' as usuario, dw.num(v.linha->>'col10') as valor,
       dw.num(v.linha->>'col11') as retencoes, dw.conv(v.linha->>'col15') as convenio, v.linha->>'col16' as reapresentacao
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('13355')
with no data;

-- #13374 Guias com Situação (uma linha por GUIA; sem filtro de período = retrato inteiro). Competência = mês da Guia - Data. Não traz valor produzido.
create materialized view if not exists dw.stg_guia as
select nullif(v.linha->>'col0','') as guia_id, dw.num(v.linha->>'col1') as valor_recebido, v.linha->>'col2' as numero_operadora,
       v.linha->>'col3' as numero_prestador, dw.dt(v.linha->>'col4') as data_guia, v.linha->>'col5' as tipo, v.linha->>'col6' as status,
       v.linha->>'col8' as motivo_pendencia, dw.conv(v.linha->>'col9') as convenio, v.linha->>'col11' as paciente,
       nullif(v.linha->>'col12','') as atendimento_id, v.linha->>'col13' as unidade, nullif(v.linha->>'col14','') as fatura_id,
       v.linha->>'col15' as fatura_status, dw.dt(v.linha->>'col18') as envio_fatura, v.linha->>'col19' as protocolo,
       dw.dt(v.linha->>'col20') as vencimento_fatura, dw.num(v.linha->>'col21') as valor_glosado
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('13374')
with no data;

-- #13295 Créditos de fatura identificados (o que entrou, por data de recebimento).
-- OS TÍTULOS DO KLINGO ESTÃO DESLOCADOS (148 de 148 linhas, 03/12/2026): col4 = LÍQUIDO, col5 = IMPOSTOS (= col12 e = soma de col8..col11), col6 = BRUTO,
-- col13 = líquido de novo. A aritmética liquido + impostos = bruto é conferida em dw.conferir_layout(); nunca usar os títulos do dicionário.
create materialized view if not exists dw.stg_credito as
select v.periodo, nullif(v.linha->>'col0','') as fatura_id, dw.dt(v.linha->>'col1') as data_recebimento, dw.conv(v.linha->>'col2') as convenio,
       v.linha->>'col3' as nota_fiscal, dw.num(v.linha->>'col6') as bruto, dw.num(v.linha->>'col5') as impostos, dw.num(v.linha->>'col4') as liquido, v.repeticoes as rep
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('13295')
with no data;

-- #13825 Agendamentos (uma linha por MARCAÇÃO: a espinha do rastreio) e #13697 NPS (por marcação).
create materialized view if not exists dw.stg_marcacao as
select v.periodo, nullif(v.linha->>'col0','') as marcacao_id, nullif(v.linha->>'col1','') as atendimento_id, nullif(v.linha->>'col2','') as prontuario,
       v.linha->>'col15' as paciente, dw.dt(v.linha->>'col3') as agendado_em, dw.dt(v.linha->>'col4') as agendado_para, v.linha->>'col5' as procedimento,
       dw.conv(v.linha->>'col6') as convenio, dw.num(v.linha->>'col8') as valor, v.linha->>'col11' as motivo_cancelamento, v.linha->>'col12' as status,
       v.linha->>'col13' as atendido, v.linha->>'col14' as unidade
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('13825')
with no data;

create materialized view if not exists dw.stg_nps as
select nullif(v.linha->>'col1','') as marcacao_id, dw.num(v.linha->>'col2') as nota, v.linha->>'col3' as classificacao, dw.dt(v.linha->>'col4') as respondido_em
from public.v_relatorio_linha_vigente v
where v.relatorio_id = dw.rid('13697')
with no data;
