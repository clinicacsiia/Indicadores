-- REGRA DA CLINICA: nunca mostrar dado sem certeza. Esta view e a UNICA que o site pode ler para o Faturamento:
-- cada indicador vem NULL (e o motivo em *_motivo) quando a verificacao dele em dw.conciliacao nao esta 'ok'.
create or replace view dw.faturamento_publicavel as
with c as (
  select
    bool_and(status='ok') filter (where verificacao='coleta_relatorio' and escopo='26')    as coleta26,
    bool_and(status='ok') filter (where verificacao='coleta_relatorio' and escopo='13329') as coleta13329,
    bool_and(status='ok') filter (where verificacao='coleta_relatorio' and escopo='13355') as coleta13355,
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
  case when c.fonte is not null and c.fonte<>'' and c.coleta13329 and c.estrutura then m.recebido_oficial end as recebido,
  case when c.fonte is not null and c.fonte<>'' and c.coleta13329 and c.estrutura then null
       else 'Fonte oficial do recebido ainda não definida pela clínica' end as recebido_motivo,
  case when c.fonte='a' and c.coleta13329 and c.copia13329 and c.estrutura then m.glosa_acatada_a end as glosa_acatada,
  case when c.fonte='a' and c.coleta13329 and c.copia13329 and c.estrutura then m.a_receber end as a_receber,
  case when c.fonte='a' and c.coleta13329 and c.copia13329 and c.estrutura then null
       else 'Depende da fonte oficial do recebido e do Controle por Convênio atualizado' end as a_receber_motivo
from m cross join c;

create or replace view public.dw_faturamento_publicavel as
select * from dw.faturamento_publicavel where is_admin();
grant select on public.dw_faturamento_publicavel to authenticated;
grant all on dw.faturamento_publicavel to postgres, service_role;
