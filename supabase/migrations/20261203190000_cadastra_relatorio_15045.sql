-- Relatório #15045 do Klingo: criado em 12/2026 para dar suporte ao pessoal do faturamento (faturamento, glosa e outros).
-- Entra em descoberta: coleta mensal desde out/2026, só para o banco registrar as colunas (dim_relatorio_coluna) e os totais.
-- Ainda não alimenta nenhum painel. Aplicado no projeto em 03/12/2026 pelo MCP (insert + update).
insert into public.dim_relatorio (klingo_id, nome, categoria, ativo, observacoes, filtro_periodo, granularidade, janela_dias, primeiro_mes, meses_a_frente, revisar_meses)
values ('15045', 'Faturamento - suporte (novo)', 'Faturamento', true,
        'Criado em 12/2026 para o pessoal do faturamento. Em descoberta (03/12): coleta mensal desde out/2026 para conferir colunas e totais.',
        'periodo0', 'mes', 90, '2026-10-01', 0, 1)
on conflict (klingo_id) do update
  set ativo = true, granularidade = 'mes', janela_dias = 90, primeiro_mes = '2026-10-01', meses_a_frente = 0, revisar_meses = 1,
      filtro_periodo = coalesce(public.dim_relatorio.filtro_periodo, 'periodo0');
