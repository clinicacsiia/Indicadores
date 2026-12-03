-- DATA WAREHOUSE (OLAP) do Indicadores — camada 1: base.
-- Camadas: bruto (fact_relatorio_linha, já existe) -> dw.stg_* (tipado) -> dw.dim_*/dw.fato_* (modelo dimensional) -> dw.mart_* (indicadores, cada um definido UMA vez)
--          + dw.conciliacao (contrato de confiança). Os painéis só leem o nível mart_/conciliacao, pelas views public.dw_* (só administrador).
-- Plano completo: PLANO_DW.md.  Nada aqui apaga dado: tudo é create / refresh.

create schema if not exists dw;
revoke all on schema dw from public, anon, authenticated;

-- ---------------------------------------------------------------- conversões seguras (texto do Klingo -> tipo)
create or replace function dw.num(t text) returns numeric
language sql immutable parallel safe as $$
  select case when t ~ '^\s*-?[0-9]+(\.[0-9]+)?\s*$' then t::numeric end
$$;

create or replace function dw.dt(t text) returns date
language sql immutable parallel safe as $$
  select case when t ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' then substr(t,1,10)::date end
$$;

-- nome do convênio como os painéis mostram (klingo_relatorios.OPERADORAS_RENOMEADAS): "SUS CURSO" é o Cetrus
create or replace function dw.conv(t text) returns text
language sql immutable parallel safe as $$
  select case when nullif(btrim(t),'') is null then null
              when upper(regexp_replace(btrim(t),'\s+',' ','g')) = 'SUS CURSO' then 'CETRUS'
              else btrim(t) end
$$;

-- id do relatório (dim_relatorio.id) pelo número do Klingo; usado para o Postgres ler só as linhas daquele relatório
create or replace function dw.rid(kid text) returns uuid
language sql stable as $$ select id from public.dim_relatorio where klingo_id::text = kid $$;

-- ---------------------------------------------------------------- configuração e histórico de cargas
create table if not exists dw.config (
  chave text primary key,
  valor text,
  explicacao text,
  atualizado_em timestamptz not null default now()
);
-- DECISÃO PENDENTE da clínica: de qual relatório sai o "recebido" oficial (a = #13329 Controle por Convênio; b = #13374 Guias; c = #13295 Créditos
-- de fatura, líquido ou bruto). Enquanto estiver vazio, o recebido aparece nas 3 fontes lado a lado e a conciliação marca "indefinido".
insert into dw.config (chave, valor, explicacao) values
  ('fonte_recebido', null, 'a | b | c_liquido | c_bruto. Vazio = ainda não decidido: o painel mostra as fontes lado a lado.'),
  ('limite_producao_pct', '2', 'Diferença máxima (%) entre Receita Produzida (#26) e Controle por Convênio (#13329) para considerar conciliado.'),
  ('dias_max_sem_coleta', '2', 'Relatório sem coleta bem-sucedida há mais dias que isto vira "desatualizado" na conciliação.')
on conflict (chave) do nothing;

create table if not exists dw.carga (
  id bigint generated always as identity primary key,
  iniciado_em timestamptz not null default now(),
  terminado_em timestamptz,
  status text not null default 'rodando',   -- rodando | ok | falhou_layout | erro
  detalhe text
);

-- ---------------------------------------------------------------- guarda de layout (o que faltava: o 13329 mudou e nada acusou)
-- 1) os títulos das colunas que o DW usa têm de estar no mesmo lugar; 2) a aritmética que define o significado das colunas do #13295 tem de continuar valendo
create or replace function dw.conferir_layout()
returns table (relatorio text, problema text, detalhe text)
language sql stable set search_path = public, dw as $$
  with esperado(kid, chave, titulo) as (values
    ('26','Data','Data'), ('26','st_operadora','Operadora'), ('26','Valor','Valor'), ('26','Quantidade','Quantidade'), ('26','Paciente','Paciente'),
    ('13329','col0','Paciente - Nome'), ('13329','col2','Convênio'), ('13329','col3','Produzido'), ('13329','col4','Recebido'), ('13329','col5','Glosa'),
    ('13329','col6','Glosa Acatada'), ('13329','col7','A Receber (Saldo)'),
    ('13328','col1','Convênio'), ('13328','col2','Data da Fatura'), ('13328','col3','Vencimento'), ('13328','col4','Nº do Lote'), ('13328','col5','Valor Bruto'),
    ('13355','col0','Fatura - Data de Emissão'), ('13355','col1','Fatura - Data de Envio'), ('13355','col2','Fatura - Data de Vencimento'),
    ('13355','col4','Fatura - Data Inicial'), ('13355','col6','Fatura - Id'), ('13355','col7','Fatura - Status'), ('13355','col10','Fatura - Valor'),
    ('13355','col11','Fatura - Valor Retenções'), ('13355','col15','Operadora - Nome'),
    ('13374','col0','Guia - Id'), ('13374','col1','Movimentação Guia - Valor Recebido'), ('13374','col4','Guia - Data'), ('13374','col9','Operadora - Nome'),
    ('13374','col11','Paciente - Nome'), ('13374','col12','Atendimento - Id'), ('13374','col14','Fatura - Id'), ('13374','col21','Movimentação Guia - Valor Glosado'),
    ('13825','col0','Id da Marcação'), ('13825','col1','Id do Atendimento'), ('13825','col4','Data Agendado Para'), ('13825','col6','Operadora'),
    ('13825','col8','Valor'), ('13825','col12','Status'), ('13825','col13','Atendido'), ('13825','col15','Paciente - Nome'),
    ('13697','col1','Id da Marcação'), ('13697','col2','NPS - Nota'),
    -- #13295: o dicionário do Klingo traz os títulos DESLOCADOS (confirmado em 148 de 148 linhas em 03/12/2026); aqui fixamos o que o dicionário DIZ
    -- para detectar se alguém "consertar" lá: se mudar, a aritmética abaixo precisa ser revista.
    ('13295','col0','Fatura'), ('13295','col1','Data do Recebimento'), ('13295','col4','Valor Bruto'), ('13295','col5','Valor Recebido'), ('13295','col12','Valor Líquido')
  )
  select e.kid, 'coluna mudou de lugar ou de nome',
         e.chave||': esperado "'||e.titulo||'", no banco "'||coalesce(c.titulo_klingo,'(sem título)')||'"'
  from esperado e
  left join public.dim_relatorio d on d.klingo_id::text = e.kid
  left join public.dim_relatorio_coluna c on c.relatorio_id = d.id and c.coluna_key = e.chave
  where c.titulo_klingo is distinct from e.titulo
  union all
  select '13295', 'aritmética das colunas não fecha',
         (x.total - x.ok)||' de '||x.total||' linhas não obedecem a col4 + col5 = col6 (líquido + impostos = bruto)'
  from (select count(*) total,
               count(*) filter (where abs(coalesce(dw.num(v.linha->>'col4'),0) + coalesce(dw.num(v.linha->>'col5'),0) - coalesce(dw.num(v.linha->>'col6'),0)) < 0.011) ok
        from public.v_relatorio_linha_vigente v where v.relatorio_id = dw.rid('13295')) x
  where x.total > 0 and x.ok::numeric / x.total < 0.999;
$$;

grant usage on schema dw to postgres, service_role;
grant all on all tables in schema dw to postgres, service_role;
grant execute on all functions in schema dw to postgres, service_role;
