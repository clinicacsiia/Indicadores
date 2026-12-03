-- Rastreio ponta a ponta: marcação -> atendimento -> guia -> fatura -> crédito, ligando os relatórios já coletados pelos IDs que eles têm em comum.
-- Só leitura (views). Mesma proteção das linhas coletadas: security_invoker + RLS de fact_relatorio_linha (só administrador lê).
--
-- Chaves usadas (conferidas nos dados em 03/12/2026):
--   13825 Agendamentos (marcação)  .Id da Marcação ── 13697 NPS.Id da Marcação                       (429 de 495 casam)
--   13825 Agendamentos             .Id do Atendimento ── 13374 Guias.Atendimento - Id                (8.915 de 10.129 casam)
--   13374 Guias                    .Fatura - Id ── 13355 Faturas emitidas.Fatura - Id               (934 de 934)
--   13374 Guias                    .Fatura - Id ── 13295 Créditos.Fatura                            (133 de 133)
-- NÃO ligam por ID (não existe ID em comum): #26 Receita Produzida, #13329 Controle por Convênio, #13339 Metas, #13402/#13404 Atendimentos,
-- #13280 Cesta (a coluna "Atendimento - Id" dele guarda a quantidade, sempre 1; usa Paciente - Id, que NÃO é o Prontuário do #13825), #13297 particular
-- (idem: "Atendimento" = quantidade) e #13328 Faturas em aberto (o "Nº do Lote" não é o Fatura - Id: 6 de 903 casam).
--
-- As chaves colN abaixo dependem do dicionário de colunas (dim_relatorio_coluna). Se o Klingo mudar o relatório, `rastreio_conferir_colunas()`
-- devolve as colunas que mudaram de lugar ou de nome (vazio = tudo certo).

create or replace function public.rastreio_conferir_colunas()
returns table (klingo_id text, coluna_key text, esperado text, atual text)
language sql
stable
security invoker
set search_path = public
as $$
  with esperado(kid, chave, titulo) as (values
    ('13825','col0','Id da Marcação'), ('13825','col1','Id do Atendimento'), ('13825','col2','Prontuário'), ('13825','col3','Data Agendado Em'),
    ('13825','col4','Data Agendado Para'), ('13825','col5','Procedimento'), ('13825','col6','Operadora'), ('13825','col8','Valor'),
    ('13825','col11','Cancelamento - Motivo'), ('13825','col12','Status'), ('13825','col13','Atendido'), ('13825','col14','Unidade'),
    ('13825','col15','Paciente - Nome'),
    ('13697','col1','Id da Marcação'), ('13697','col2','NPS - Nota'), ('13697','col3','NPS - Classificação'), ('13697','col4','NPS - Data de Resposta'),
    ('13374','col0','Guia - Id'), ('13374','col1','Movimentação Guia - Valor Recebido'), ('13374','col4','Guia - Data'), ('13374','col5','Guia - Tipo'),
    ('13374','col6','Guia - Status'), ('13374','col8','Guia - Pendência / Motivo Glosa'), ('13374','col9','Operadora - Nome'),
    ('13374','col11','Paciente - Nome'), ('13374','col12','Atendimento - Id'), ('13374','col14','Fatura - Id'), ('13374','col15','Fatura - Status'),
    ('13374','col21','Movimentação Guia - Valor Glosado'),
    ('13355','col6','Fatura - Id'), ('13355','col7','Fatura - Status'), ('13355','col10','Fatura - Valor'), ('13355','col11','Fatura - Valor Retenções'),
    ('13355','col15','Operadora - Nome'),
    ('13295','col0','Fatura'), ('13295','col1','Data do Recebimento'), ('13295','col4','Valor Bruto'), ('13295','col5','Valor Recebido'),
    ('13295','col12','Valor Líquido')
  )
  select e.kid, e.chave, e.titulo, c.titulo_klingo
  from esperado e
  left join public.dim_relatorio d on d.klingo_id::text = e.kid
  left join public.dim_relatorio_coluna c on c.relatorio_id = d.id and c.coluna_key = e.chave
  where c.titulo_klingo is distinct from e.titulo;
$$;

-- Uma linha por MARCAÇÃO (a espinha do rastreio), com o que se achou dela nos outros relatórios.
create or replace view public.rastreio_marcacao
with (security_invoker = true) as
with
marc as (
  select v.periodo,
         nullif(v.linha->>'col0','')  as marcacao_id,
         nullif(v.linha->>'col1','')  as atendimento_id,
         nullif(v.linha->>'col2','')  as prontuario,
         v.linha->>'col15'            as paciente,
         v.linha->>'col3'             as agendado_em,
         v.linha->>'col4'             as agendado_para,
         v.linha->>'col5'             as procedimento,
         v.linha->>'col6'             as operadora,
         nullif(v.linha->>'col8','')::numeric as valor_agendado,
         v.linha->>'col12'            as status,
         v.linha->>'col13'            as atendido,
         v.linha->>'col11'            as motivo_cancelamento,
         v.linha->>'col14'            as unidade
  from public.v_relatorio_linha_vigente v
  where v.relatorio_id = (select id from public.dim_relatorio where klingo_id::text = '13825')
),
nps as (
  select nullif(v.linha->>'col1','') as marcacao_id,
         max(nullif(v.linha->>'col2','')::numeric) as nps_nota,
         max(v.linha->>'col3') as nps_classificacao,
         max(v.linha->>'col4') as nps_respondido_em
  from public.v_relatorio_linha_vigente v
  where v.relatorio_id = (select id from public.dim_relatorio where klingo_id::text = '13697')
  group by 1
),
guia as (
  select nullif(v.linha->>'col12','') as atendimento_id,
         count(*)                                              as guias,
         sum(coalesce(nullif(v.linha->>'col1','')::numeric,0)) as guias_valor_recebido,
         sum(coalesce(nullif(v.linha->>'col21','')::numeric,0)) as guias_valor_glosado,
         array_agg(distinct nullif(v.linha->>'col14','')) filter (where nullif(v.linha->>'col14','') is not null) as faturas
  from public.v_relatorio_linha_vigente v
  where v.relatorio_id = (select id from public.dim_relatorio where klingo_id::text = '13374')
  group by 1
),
fat as (
  select nullif(v.linha->>'col6','') as fatura_id,
         max(v.linha->>'col7') as status,
         max(nullif(v.linha->>'col10','')::numeric) as valor
  from public.v_relatorio_linha_vigente v
  where v.relatorio_id = (select id from public.dim_relatorio where klingo_id::text = '13355')
  group by 1
),
fat_do_atendimento as (
  select g.atendimento_id,
         count(f.fatura_id)                                   as faturas_encontradas,
         sum(f.valor)                                         as faturas_valor,
         bool_or(f.status in ('Cancelada'))                   as tem_fatura_cancelada,
         string_agg(distinct f.status, ', ')                  as faturas_status
  from guia g
  cross join lateral unnest(g.faturas) as fid(fatura_id)
  join fat f on f.fatura_id = fid.fatura_id
  group by 1
)
select m.*,
       case
         when m.atendimento_id is null and m.status = 'Cancelada' then '1-marcação cancelada, sem atendimento'
         when m.atendimento_id is null and m.atendido = 'N'       then '2-marcação sem atendimento (não compareceu ou ainda não ocorreu)'
         when m.atendimento_id is null                            then '3-sem atendimento (outro motivo)'
         when m.status = 'Cancelada'                              then '4-atendido, mas marcação consta cancelada (conferir)'
         when g.atendimento_id is null                            then '5-atendido, sem guia no relatório de guias (particular ou ainda não lançada)'
         when g.faturas is null                                   then '6-guia sem fatura'
         else                                                          '7-marcação > atendimento > guia > fatura'
       end as etapa_alcancada,
       n.nps_nota, n.nps_classificacao, n.nps_respondido_em,
       g.guias, g.guias_valor_recebido, g.guias_valor_glosado, g.faturas,
       fa.faturas_encontradas, fa.faturas_valor, fa.faturas_status
from marc m
left join nps n on n.marcacao_id = m.marcacao_id
left join guia g on g.atendimento_id = m.atendimento_id
left join fat_do_atendimento fa on fa.atendimento_id = m.atendimento_id;

-- O resumo de cobertura: quantas marcações chegam a cada etapa (para ver o que ficou de fora; nada some em silêncio).
create or replace view public.rastreio_cobertura
with (security_invoker = true) as
select etapa_alcancada, count(*) as marcacoes,
       round(100.0 * count(*) / sum(count(*)) over (), 1) as pct
from public.rastreio_marcacao
group by etapa_alcancada;

-- Só administrador (a RLS das linhas coletadas já bloqueia o resto; aqui tira o acesso anônimo por garantia).
revoke all on public.rastreio_marcacao from anon;
revoke all on public.rastreio_cobertura from anon;
grant select on public.rastreio_marcacao to authenticated;
grant select on public.rastreio_cobertura to authenticated;
