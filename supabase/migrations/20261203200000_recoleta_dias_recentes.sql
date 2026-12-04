-- Relatórios diários (#13404 Fluxo na Recepção, #13339 base das Metas, #13397): um dia passado era coletado UMA vez, logo depois da
-- meia-noite, e nunca mais. Correção feita no Klingo depois disso (check-in atrasado, convênio trocado) não chegava ao banco, enquanto o
-- #13402 (mensal) é refeito a cada 5 h: o Atendimento mostrava as duas versões ao mesmo tempo (ex.: SULAMERICA, Santa Izabel).
-- Agora os últimos 7 dias são coletados de novo uma vez por dia (3 relatórios x 7 dias = ~21 consultas a mais por dia no Klingo).
-- Só muda a condição de "dia já coletado" em pend_dia; o resto da função é o que estava no banco em 03/12/2026.
-- Aplicado no projeto em 03/12/2026 pelo MCP (create or replace).
create or replace function public.proximos_trabalhos(p_limite integer default 30, p_frescor_minutos integer default 300)
 returns table(relatorio_id uuid, klingo_id text, periodo date, restantes bigint)
 language sql
 stable
 set search_path to ''
as $function$
  with hoje as (
    select (now() at time zone 'America/Sao_Paulo')::date as d
  ),
  rel as (
    select id, klingo_id, periodicidade, granularidade, primeiro_mes, meses_a_frente, revisar_meses,
      case when filtro_periodo is null or periodo_validado_em is null then 1 else janela_dias end as janela,
      (filtro_periodo is not null and periodo_validado_em is null) as a_comprovar
    from public.dim_relatorio
    where ativo and supersedido_por is null and (pausado_ate is null or pausado_ate <= now())
      and pg_database_size(current_database()) < 470000000
  ),
  pares_dia as (
    select r.id, r.klingo_id, r.periodicidade, r.a_comprovar, g::date as periodo, h.d as hoje
    from rel r
    cross join hoje h
    cross join lateral generate_series(
      (case when r.periodicidade = 'pontual' then h.d else h.d - (r.janela - 1) end)::timestamp,
      h.d::timestamp,
      interval '1 day'
    ) g
    where coalesce(r.granularidade, 'dia') = 'dia'
  ),
  pend_dia as (
    select p.id, p.klingo_id, p.periodo, (p.periodo = p.hoje) as atual
    from pares_dia p
    where
      case when p.periodicidade = 'pontual'
        then not exists (
          select 1 from public.sync_relatorio_runs s where s.relatorio_id = p.id and s.status = 'success'
        )
        else not exists (
          select 1 from public.sync_relatorio_runs s
          where s.relatorio_id = p.id and s.periodo = p.periodo and s.status = 'success'
            and not (p.a_comprovar and p.periodo = p.hoje)
            and (s.finished_at at time zone 'America/Sao_Paulo')::date > p.periodo
            and (
              -- dia antigo (mais de 7 dias): basta uma coleta feita depois que ele acabou
              p.periodo < p.hoje - 7
              -- últimos 7 dias: coletado de novo uma vez por dia, para pegar as correções feitas no Klingo
              or (p.periodo < p.hoje and s.finished_at > now() - interval '24 hours')
              -- hoje: refeito quando o frescor vence
              or s.finished_at > now() - make_interval(mins => greatest(p_frescor_minutos, 1))
            )
        )
      end
      and not exists (
        select 1 from public.sync_relatorio_runs s
        where s.relatorio_id = p.id and s.periodo = p.periodo
          and ((s.status = 'running' and s.started_at > now() - interval '5 minutes')
            or (s.status = 'error' and s.started_at > now() - interval '30 minutes'))
      )
      and (select count(*) from public.sync_relatorio_runs s
           where s.relatorio_id = p.id and s.periodo = p.periodo and s.status = 'running'
             and s.started_at < now() - interval '5 minutes' and s.started_at > now() - interval '3 hours') < 2
  ),
  pares_mes as (
    select r.id, r.klingo_id, r.revisar_meses, r.a_comprovar, g::date as periodo, h.d as hoje
    from rel r
    cross join hoje h
    cross join lateral generate_series(
      (case when r.a_comprovar or r.primeiro_mes is null then date_trunc('month', h.d::timestamp) else r.primeiro_mes::timestamp end),
      date_trunc('month', h.d::timestamp) + make_interval(months => r.meses_a_frente),
      interval '1 month'
    ) g
    where r.granularidade = 'mes'
  ),
  pend_mes as (
    select m.id, m.klingo_id, m.periodo, (m.periodo = date_trunc('month', m.hoje::timestamp)::date) as atual
    from pares_mes m
    where not exists (
        select 1 from public.sync_relatorio_runs s
        where s.relatorio_id = m.id and s.periodo = m.periodo and s.status = 'success'
          and not (m.a_comprovar and m.periodo = date_trunc('month', m.hoje::timestamp)::date)
          and (
            case when m.periodo >= (date_trunc('month', m.hoje::timestamp) - make_interval(months => coalesce(m.revisar_meses, 2)))::date
              then s.finished_at > now() - make_interval(mins => greatest(p_frescor_minutos, 1))
              else (m.revisar_meses is not null or s.finished_at > now() - interval '24 hours')
            end
          )
      )
      and not exists (
        select 1 from public.sync_relatorio_runs s
        where s.relatorio_id = m.id and s.periodo = m.periodo
          and ((s.status = 'running' and s.started_at > now() - interval '5 minutes')
            or (s.status = 'error' and s.started_at > now() - interval '30 minutes'))
      )
      and (select count(*) from public.sync_relatorio_runs s
           where s.relatorio_id = m.id and s.periodo = m.periodo and s.status = 'running'
             and s.started_at < now() - interval '5 minutes' and s.started_at > now() - interval '3 hours') < 2
  ),
  pend_snap as (
    select r.id, r.klingo_id, date '2000-01-01' as periodo, true as atual
    from rel r
    where r.granularidade = 'snapshot'
      and not exists (
        select 1 from public.sync_relatorio_runs s
        where s.relatorio_id = r.id and s.periodo = date '2000-01-01' and s.status = 'success'
          and s.finished_at > now() - make_interval(mins => greatest(p_frescor_minutos, 1))
      )
      and not exists (
        select 1 from public.sync_relatorio_runs s
        where s.relatorio_id = r.id and s.periodo = date '2000-01-01'
          and ((s.status = 'running' and s.started_at > now() - interval '5 minutes')
            or (s.status = 'error' and s.started_at > now() - interval '30 minutes'))
      )
      and (select count(*) from public.sync_relatorio_runs s
           where s.relatorio_id = r.id and s.periodo = date '2000-01-01' and s.status = 'running'
             and s.started_at < now() - interval '5 minutes' and s.started_at > now() - interval '3 hours') < 2
  ),
  todos as (
    select * from pend_dia
    union all
    select * from pend_mes
    union all
    select * from pend_snap
  )
  select id, klingo_id, periodo, count(*) over ()
  from todos
  order by atual desc, periodo desc, klingo_id
  limit greatest(least(p_limite, 100), 1);
$function$;
