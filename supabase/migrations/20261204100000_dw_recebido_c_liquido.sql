-- Fonte oficial do recebido definida pela clinica em 04/12/2026: c_liquido (creditos de fatura, #13295, liquido).
-- update dw.config set valor='c_liquido' where chave='fonte_recebido';  (ja aplicado)
-- Mes/convenio sem credito identificado e R$ 0 (nada identificado), nao 'sem certeza': o credito so existe depois que o convenio paga.
create or replace view dw.faturamento_publicavel as
with c as (
  select
    bool_and(status='ok') filter (where verificacao='coleta_relatorio' and escopo='26')    as coleta26,
    bool_and(status='ok') filter (where verificacao='coleta_relatorio' and escopo='13329') as coleta13329,
    bool_and(status='ok') filter (where verificacao='coleta_relatorio' and escopo='13355') as coleta13355,
    bool_and(status='ok') filter (where verificacao='coleta_relatorio' and escopo='13295') as coleta13295,
    bool_and(status='ok') filter (where verificacao='copia_do_painel' and escopo='Controle por Convênio') as copia13329,
    bool_and(status='ok') filter (where verificacao in ('guia_fatura_existe','layout_relatorios','rastreio_fecha')) as estrutura,
    (select valor from dw.config where chave='fonte_recebido') as fonte
  from dw.conciliacao
),
m as (select m.*, (select status from dw.conciliacao k where k.verificacao='producao_26_x_13329' and k.escopo=m.mes) as st_prod from dw.mart_faturamento_mes_convenio m)
select m.mes, m.convenio,
  case when c.coleta26 and c.coleta13329 and c.estrutura and m.st_prod='ok' then m.produzido end as produzido,
  case when c.coleta26 and c.coleta13329 and c.estrutura and m.st_prod='ok' then null
       when m.st_prod is null then 'Sem conferência do mês entre os relatórios'
       when m.st_prod<>'ok' then 'Receita Produzida e Controle por Convênio não conferem neste mês'
       else 'Relatório desatualizado ou estrutura não conferida' end as produzido_motivo,
  case when c.coleta13355 and c.estrutura then m.faturado end as faturado,
  case when c.coleta13355 and c.estrutura then null else 'Faturas desatualizadas ou estrutura não conferida' end as faturado_motivo,
  case when c.estrutura and c.fonte is not null and c.fonte<>'' and (case when c.fonte like 'c\_%' then c.coleta13295 else c.coleta13329 end) then coalesce(m.recebido_oficial, 0) end as recebido,
  case when c.estrutura and c.fonte is not null and c.fonte<>'' and (case when c.fonte like 'c\_%' then c.coleta13295 else c.coleta13329 end) then null
       when c.fonte is null or c.fonte='' then 'Fonte oficial do recebido ainda não definida pela clínica'
       else 'Relatório da fonte do recebido desatualizado ou estrutura não conferida' end as recebido_motivo,
  case when c.fonte='a' and c.coleta13329 and c.copia13329 and c.estrutura then m.glosa_acatada_a end as glosa_acatada,
  case when c.fonte='a' and c.coleta13329 and c.copia13329 and c.estrutura then m.a_receber end as a_receber,
  case when c.fonte='a' and c.coleta13329 and c.copia13329 and c.estrutura then null
       else 'Depende da fonte oficial do recebido e do Controle por Convênio atualizado' end as a_receber_motivo
from m cross join c;

