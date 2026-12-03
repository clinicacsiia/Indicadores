-- DW camada 3 e 4: dimensões, fatos, MART dos indicadores, CONCILIAÇÃO, carga com guarda de layout, exposição só-administrador e agendamento.
-- Definição ÚNICA dos indicadores do Faturamento (mart_faturamento_mes_convenio). Os painéis devem ler daqui; ver PLANO_DW.md.

insert into dw.config (chave, valor, explicacao) values
  ('inicio_klingo', '2026-09-01', 'Faturas e guias anteriores a esta data são de teste ou do sistema anterior e ficam fora dos indicadores (painel_comum.INICIO_KLINGO_DIA).')
on conflict (chave) do nothing;

-- ---------------------------------------------------------------- dimensões
create materialized view if not exists dw.dim_data as
select d::date as data, to_char(d,'YYYY-MM') as mes, to_char(d,'YYYY-MM-01')::date as mes_inicio,
       extract(year from d)::int as ano, extract(month from d)::int as mes_num, extract(isodow from d)::int in (6,7) as fim_de_semana
from generate_series('2026-01-01'::date, '2027-12-31'::date, interval '1 day') d;

create materialized view if not exists dw.dim_convenio as
select convenio, upper(convenio) = 'PARTICULAR' as particular
from (select convenio from dw.stg_producao union select convenio from dw.stg_controle union select convenio from dw.stg_fatura
      union select convenio from dw.stg_guia union select convenio from dw.stg_credito union select convenio from dw.stg_marcacao) x
where convenio is not null
with no data;

-- ---------------------------------------------------------------- fatos
-- Fatura: uma linha por fatura emitida, com o que as guias e os créditos dizem dela. É aqui que "faturado" e "recebido" se encontram, pelo ID da fatura.
create materialized view if not exists dw.fato_fatura as
select f.fatura_id, f.convenio, f.status, f.emissao, f.envio, f.vencimento, f.data_inicial, to_char(f.data_inicial,'YYYY-MM') as competencia,
       f.valor, f.retencoes, f.protocolo,
       (f.envio - f.emissao) as dias_emissao_envio,
       g.guias, g.guias_valor_recebido, g.guias_valor_glosado,
       c.creditos, c.cred_bruto, c.cred_impostos, c.cred_liquido, c.primeiro_recebimento
from dw.stg_fatura f
left join (select fatura_id, count(*) guias, sum(coalesce(valor_recebido,0)) guias_valor_recebido, sum(coalesce(valor_glosado,0)) guias_valor_glosado
           from dw.stg_guia where fatura_id is not null group by 1) g on g.fatura_id = f.fatura_id
left join (select fatura_id, count(*) creditos, sum(coalesce(bruto,0)*rep) cred_bruto, sum(coalesce(impostos,0)*rep) cred_impostos,
                  sum(coalesce(liquido,0)*rep) cred_liquido, min(data_recebimento) primeiro_recebimento
           from dw.stg_credito where fatura_id is not null group by 1) c on c.fatura_id = f.fatura_id
where f.fatura_id is not null
with no data;

-- Guia: uma linha por guia, ligada à fatura.
create materialized view if not exists dw.fato_guia as
select g.guia_id, g.atendimento_id, g.convenio, g.paciente, g.data_guia, to_char(g.data_guia,'YYYY-MM') as mes, g.tipo, g.status, g.motivo_pendencia,
       g.valor_recebido, g.valor_glosado, g.fatura_id, f.status as fatura_status_emitida, f.competencia as fatura_competencia,
       (g.fatura_id is not null and f.fatura_id is null) as fatura_nao_encontrada
from dw.stg_guia g
left join dw.fato_fatura f on f.fatura_id = g.fatura_id
with no data;

-- Marcação: a espinha do rastreio (marcação -> atendimento -> guia -> fatura), com NPS. Mesmas etapas da view public.rastreio_marcacao.
create materialized view if not exists dw.fato_marcacao as
with guia as (
  select atendimento_id, count(*) guias, sum(coalesce(valor_recebido,0)) valor_recebido, sum(coalesce(valor_glosado,0)) valor_glosado,
         array_agg(distinct fatura_id) filter (where fatura_id is not null) faturas
  from dw.stg_guia where atendimento_id is not null group by 1
),
fat as (
  select g.atendimento_id, count(distinct f.fatura_id) faturas_encontradas, sum(f.valor) faturas_valor, string_agg(distinct f.status, ', ') faturas_status
  from guia g cross join lateral unnest(g.faturas) u(fid) join dw.stg_fatura f on f.fatura_id = u.fid group by 1
)
select m.marcacao_id, m.atendimento_id, m.prontuario, m.paciente, m.agendado_em, m.agendado_para, to_char(m.agendado_para,'YYYY-MM') as mes,
       m.procedimento, m.convenio, m.valor as valor_agendado, m.status, m.atendido, m.motivo_cancelamento, m.unidade,
       case
         when m.atendimento_id is null and m.status = 'Cancelada' then '1-marcação cancelada, sem atendimento'
         when m.atendimento_id is null and m.atendido = 'N'       then '2-marcação sem atendimento (não compareceu ou ainda não ocorreu)'
         when m.atendimento_id is null                            then '3-sem atendimento (outro motivo)'
         when m.status = 'Cancelada'                              then '4-atendido, mas marcação consta cancelada (conferir)'
         when g.atendimento_id is null                            then '5-atendido, sem guia (particular ou ainda não lançada)'
         when g.faturas is null                                   then '6-guia sem fatura'
         else                                                          '7-marcação > atendimento > guia > fatura'
       end as etapa,
       n.nota as nps_nota, n.classificacao as nps_classificacao, n.respondido_em as nps_respondido_em,
       g.guias, g.valor_recebido as guias_valor_recebido, g.valor_glosado as guias_valor_glosado, f.faturas_encontradas, f.faturas_valor, f.faturas_status
from dw.stg_marcacao m
left join dw.stg_nps n on n.marcacao_id = m.marcacao_id
left join guia g on g.atendimento_id = m.atendimento_id
left join fat f on f.atendimento_id = m.atendimento_id
with no data;

-- ---------------------------------------------------------------- MART: indicadores do Faturamento por mês de competência e convênio
-- Definições (cada uma UMA vez; os painéis não refazem a conta):
--   produzido            = #26 Receita Produzida, mês do atendimento (a "produção" da nomenclatura do README). Inclui PARTICULAR.
--   produzido_13329      = #13329, só convênios: serve para CONCILIAR com o #26 (limite em dw.config).
--   faturado             = faturas não canceladas do #13355, mês da Data Inicial do período faturado, desde o início do Klingo.
--   recebido_a/b/c       = o mesmo "recebido" visto por 3 relatórios (a=#13329 por competência; b=#13374 por mês da guia; c=#13295 atribuído à competência da fatura).
--                          Enquanto dw.config.fonte_recebido estiver vazio, NÃO há recebido oficial: recebido_oficial é nulo e recebido_status = 'indefinido'.
--   a_receber            = produzido_13329 - recebido_a - glosa_acatada_a. NÃO usa o "A Receber (Saldo)" do #13329 (no formato novo ele vale -produzido nas linhas recebidas).
--   produzido_sem_fatura = produzido_13329 - faturado (positivo = ainda falta faturar).
create materialized view if not exists dw.mart_faturamento_mes_convenio as
with cfg as (
  select (select valor from dw.config where chave='fonte_recebido') fonte,
         to_char((select valor from dw.config where chave='inicio_klingo')::date,'YYYY-MM') mes_min
),
p26 as (select to_char(data,'YYYY-MM') mes, convenio, sum(coalesce(valor,0)*rep) produzido, sum(coalesce(quantidade,0)*rep) quantidade
        from dw.stg_producao where data is not null group by 1,2),
c as (select to_char(periodo,'YYYY-MM') mes, convenio, sum(coalesce(produzido,0)*rep) produzido_13329, sum(coalesce(recebido,0)*rep) recebido_a,
             sum(coalesce(glosa,0)*rep) glosa_a, sum(coalesce(glosa_acatada,0)*rep) glosa_acatada_a, sum(rep) linhas_13329
      from dw.stg_controle group by 1,2),
f as (select competencia mes, convenio,
             sum(valor) filter (where status <> 'Cancelada') faturado,
             sum(valor) filter (where status = 'A Enviar') faturado_a_enviar,
             count(*) filter (where status <> 'Cancelada') faturas,
             count(*) filter (where status = 'Cancelada') faturas_canceladas,
             sum(cred_bruto) filter (where status <> 'Cancelada') recebido_c_bruto,
             sum(cred_liquido) filter (where status <> 'Cancelada') recebido_c_liquido,
             sum(cred_impostos) filter (where status <> 'Cancelada') recebido_c_impostos
      from dw.fato_fatura where competencia is not null and emissao >= (select valor from dw.config where chave='inicio_klingo')::date group by 1,2),
g as (select mes, convenio, count(*) guias, sum(coalesce(valor_recebido,0)) recebido_b, sum(coalesce(valor_glosado,0)) glosa_b
      from dw.fato_guia where data_guia >= (select valor from dw.config where chave='inicio_klingo')::date group by 1,2),
chaves as (select mes, convenio from p26 union select mes, convenio from c union select mes, convenio from f union select mes, convenio from g)
select k.mes, k.convenio, coalesce(dc.particular, upper(k.convenio)='PARTICULAR') as particular,
       p26.produzido, p26.quantidade,
       c.produzido_13329, c.linhas_13329,
       case when coalesce(dc.particular,false) then null else coalesce(p26.produzido,0) - coalesce(c.produzido_13329,0) end as dif_26_13329,
       case when coalesce(dc.particular,false) or coalesce(c.produzido_13329,0) = 0 then null
            else round(100.0 * (coalesce(p26.produzido,0) - c.produzido_13329) / c.produzido_13329, 2) end as dif_26_13329_pct,
       f.faturado, f.faturado_a_enviar, f.faturas, f.faturas_canceladas,
       c.produzido_13329 - coalesce(f.faturado,0) as produzido_sem_fatura,
       g.guias, c.recebido_a, g.recebido_b, f.recebido_c_liquido, f.recebido_c_bruto, f.recebido_c_impostos,
       c.glosa_a, c.glosa_acatada_a, g.glosa_b,
       c.produzido_13329 - coalesce(c.recebido_a,0) - coalesce(c.glosa_acatada_a,0) as a_receber,
       case cfg.fonte when 'a' then c.recebido_a when 'b' then g.recebido_b when 'c_liquido' then f.recebido_c_liquido when 'c_bruto' then f.recebido_c_bruto end as recebido_oficial,
       case when cfg.fonte in ('a','b','c_liquido','c_bruto') then 'oficial: '||cfg.fonte else 'indefinido' end as recebido_status
from chaves k
cross join cfg
left join dw.dim_convenio dc on dc.convenio = k.convenio
left join p26 on p26.mes = k.mes and p26.convenio = k.convenio
left join c   on c.mes   = k.mes and c.convenio   = k.convenio
left join f   on f.mes   = k.mes and f.convenio   = k.convenio
left join g   on g.mes   = k.mes and g.convenio   = k.convenio
where k.mes >= cfg.mes_min and k.convenio is not null
with no data;

-- ---------------------------------------------------------------- CONCILIAÇÃO: o contrato de confiança. Cada linha é uma conferência; status: ok | divergente | desatualizado | indefinido | falhou.
create or replace view dw.conciliacao as
with lim as (select dw.num(valor) pct from dw.config where chave='limite_producao_pct'),
     dias as (select dw.num(valor) d from dw.config where chave='dias_max_sem_coleta')
-- 1. produzido: Receita Produzida (#26) x Controle por Convênio (#13329), só convênios, por mês
select 'producao_26_x_13329' as verificacao, m.mes as escopo, 'Receita Produzida (#26) x Controle por Convênio (#13329), só convênios' as descricao,
       sum(m.produzido) filter (where not m.particular) as valor_a, sum(m.produzido_13329) as valor_b,
       sum(m.produzido) filter (where not m.particular) - sum(m.produzido_13329) as diferenca,
       round(100.0 * (sum(m.produzido) filter (where not m.particular) - sum(m.produzido_13329)) / nullif(sum(m.produzido_13329),0), 2) as diferenca_pct,
       case when abs(100.0 * (sum(m.produzido) filter (where not m.particular) - sum(m.produzido_13329)) / nullif(sum(m.produzido_13329),0)) <= (select pct from lim) then 'ok' else 'divergente' end as status,
       'Os dois relatórios medem a produção de convênios; diferença maior que o limite indica guia lançada depois do fechamento, filtro diferente ou dado velho.' as explicacao
from dw.mart_faturamento_mes_convenio m group by m.mes
union all
-- 2. recebido: as três fontes lado a lado (informativo até a clínica decidir a oficial)
select 'recebido_fontes', m.mes, 'Recebido por competência: #13329 (a) x #13374 guias (b) x #13295 créditos líquidos (c)',
       sum(m.recebido_a), sum(m.recebido_b), sum(m.recebido_a) - sum(m.recebido_b),
       round(100.0 * (sum(m.recebido_a) - sum(m.recebido_b)) / nullif(sum(m.recebido_a),0), 2),
       case when (select valor from dw.config where chave='fonte_recebido') is null then 'indefinido'
            when abs(coalesce(sum(m.recebido_a),0) - coalesce(sum(m.recebido_b),0)) < 1 then 'ok' else 'divergente' end,
       'c (líquido) = '||coalesce(round(sum(m.recebido_c_liquido),2)::text,'0')||'. Os três relatórios medem coisas diferentes (a: por competência da produção; b: por guia; c: crédito identificado na fatura). Definir dw.config.fonte_recebido.'
from dw.mart_faturamento_mes_convenio m group by m.mes
union all
-- 3. rastreio: todas as marcações têm de cair em alguma etapa
select 'rastreio_fecha', null, 'Marcações no relatório #13825 x marcações no rastreio (nada pode sumir)',
       (select count(*) from dw.stg_marcacao), (select count(*) from dw.fato_marcacao),
       (select count(*) from dw.stg_marcacao) - (select count(*) from dw.fato_marcacao), null,
       case when (select count(*) from dw.stg_marcacao) = (select count(*) from dw.fato_marcacao) then 'ok' else 'falhou' end,
       'A junção com NPS, guias e faturas não pode duplicar nem perder marcações.'
union all
-- 4. guias cujo Fatura - Id não existe no relatório de faturas
select 'guia_fatura_existe', null, 'Guias (#13374) que apontam para uma fatura que não está no #13355',
       (select count(*) from dw.fato_guia where fatura_nao_encontrada), 0, (select count(*) from dw.fato_guia where fatura_nao_encontrada), null,
       case when (select count(*) from dw.fato_guia where fatura_nao_encontrada) = 0 then 'ok' else 'divergente' end,
       'Fatura emitida fora da janela coletada do #13355 ou ID divergente.'
union all
-- 5. créditos cujo Fatura não existe no relatório de faturas
select 'credito_fatura_existe', null, 'Créditos (#13295) que apontam para uma fatura que não está no #13355',
       (select count(*) from dw.stg_credito c where c.fatura_id is not null and not exists (select 1 from dw.stg_fatura f where f.fatura_id = c.fatura_id)), 0,
       (select count(*) from dw.stg_credito c where c.fatura_id is not null and not exists (select 1 from dw.stg_fatura f where f.fatura_id = c.fatura_id)), null,
       case when (select count(*) from dw.stg_credito c where c.fatura_id is not null and not exists (select 1 from dw.stg_fatura f where f.fatura_id = c.fatura_id)) = 0 then 'ok' else 'divergente' end,
       'Crédito identificado numa fatura que o painel não conhece: o recebido ficaria sem o faturado correspondente.'
union all
-- 6. layout dos relatórios (o que faltava quando o #13329 mudou)
select 'layout_relatorios', null, 'Colunas dos relatórios no mesmo lugar e aritmética do #13295 valendo',
       (select count(*) from dw.conferir_layout()), 0, (select count(*) from dw.conferir_layout()), null,
       case when (select count(*) from dw.conferir_layout()) = 0 then 'ok' else 'falhou' end,
       coalesce((select string_agg(relatorio||': '||detalhe, ' | ') from dw.conferir_layout()), 'Nenhuma coluna mudou.')
union all
-- 7. coleta: cada relatório do Faturamento foi coletado há pouco?
select 'coleta_relatorio', d.klingo_id::text, 'Última coleta bem-sucedida de '||d.nome,
       null, null, null, null,
       case when max(r.finished_at) is null then 'falhou'
            when max(r.finished_at) < now() - make_interval(days => (select d from dias)::int) then 'desatualizado' else 'ok' end,
       'Última coleta: '||coalesce(to_char(max(r.finished_at) at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI'),'nunca')
from public.dim_relatorio d
left join public.sync_relatorio_runs r on r.relatorio_id = d.id and r.status = 'success'
where d.klingo_id::text in ('26','13329','13328','13355','13374','13295','13825','13697')
group by d.klingo_id, d.nome
union all
-- 8. a carga do próprio DW
select 'carga_dw', null, 'Última carga do data warehouse', null, null, null, null,
       case when c.status = 'ok' and c.terminado_em > now() - interval '3 hours' then 'ok'
            when c.status is null then 'falhou' when c.status <> 'ok' then 'falhou' else 'desatualizado' end,
       coalesce(c.status||' em '||to_char(c.terminado_em at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI')||coalesce(' — '||c.detalhe,''), 'Nenhuma carga feita.')
from (select 1) x left join lateral (select status, terminado_em, detalhe from dw.carga order by id desc limit 1) c on true
union all
-- 9. a cópia que o painel Python guarda de cada aba (pegaria o caso do #13329 parado em 19/11)
select 'copia_do_painel', pm.aba, 'Cópia guardada pelo painel Faturamento: aba '||pm.aba, null, null, null, null,
       case when max(pm.atualizado_em) < now() - make_interval(days => (select d from dias)::int) then 'desatualizado' else 'ok' end,
       'Última atualização da aba: '||to_char(max(pm.atualizado_em) at time zone 'America/Sao_Paulo','DD/MM/YYYY HH24:MI')
from public.painel_mes pm where pm.painel = 'faturamento' group by pm.aba;

-- ---------------------------------------------------------------- carga: confere o layout ANTES; se algo mudou, NÃO atualiza e registra (nunca mais "mantive o que já estava guardado" em silêncio)
create or replace function dw.atualizar() returns text
language plpgsql set search_path = public, dw set statement_timeout = '20min' as $$
declare v_id bigint; v_prob text; t text;
begin
  insert into dw.carga (status) values ('rodando') returning id into v_id;
  select string_agg(relatorio||': '||detalhe, ' | ') into v_prob from dw.conferir_layout();
  if v_prob is not null then
    update dw.carga set status = 'falhou_layout', terminado_em = now(), detalhe = v_prob where id = v_id;
    return 'falhou_layout: '||v_prob;
  end if;
  foreach t in array array['stg_producao','stg_controle','stg_aberto','stg_fatura','stg_guia','stg_credito','stg_marcacao','stg_nps',
                           'dim_convenio','fato_fatura','fato_guia','fato_marcacao','mart_faturamento_mes_convenio'] loop
    execute format('refresh materialized view dw.%I', t);
  end loop;
  update dw.carga set status = 'ok', terminado_em = now(), detalhe = (select count(*) from dw.stg_marcacao)||' marcações, '||(select count(*) from dw.stg_guia)||' guias, '||(select count(*) from dw.stg_controle)||' linhas do #13329' where id = v_id;
  return 'ok';
exception when others then
  update dw.carga set status = 'erro', terminado_em = now(), detalhe = sqlerrm where id = v_id;
  return 'erro: '||sqlerrm;
end $$;

-- ---------------------------------------------------------------- exposição: só administrador (as views rodam como dono, por isso o filtro is_admin() em cada uma)
create or replace view public.dw_mart_faturamento_mes_convenio as select * from dw.mart_faturamento_mes_convenio where public.is_admin();
create or replace view public.dw_fato_fatura as select * from dw.fato_fatura where public.is_admin();
create or replace view public.dw_fato_guia as select * from dw.fato_guia where public.is_admin();
create or replace view public.dw_fato_marcacao as select * from dw.fato_marcacao where public.is_admin();
create or replace view public.dw_conciliacao as select * from dw.conciliacao where public.is_admin();
create or replace view public.dw_carga as select * from dw.carga where public.is_admin();
revoke all on public.dw_mart_faturamento_mes_convenio, public.dw_fato_fatura, public.dw_fato_guia, public.dw_fato_marcacao, public.dw_conciliacao, public.dw_carga from anon;
grant select on public.dw_mart_faturamento_mes_convenio, public.dw_fato_fatura, public.dw_fato_guia, public.dw_fato_marcacao, public.dw_conciliacao, public.dw_carga to authenticated;

grant all on all tables in schema dw to postgres, service_role;
grant execute on all functions in schema dw to postgres, service_role;

-- carga automática: de hora em hora (a coleta do Klingo roda a cada 5 min)
select cron.schedule('dw-atualizar', '20 * * * *', 'select dw.atualizar()');
