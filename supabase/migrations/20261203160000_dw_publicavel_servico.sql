-- Leitura da camada "publicavel" pelo SERVIDOR dos paineis (chave de servico). A view public.dw_faturamento_publicavel filtra is_admin()
-- (para pessoas logadas); o gerador Python roda com a chave de servico, que nao e "admin" de pessoa, por isso esta copia.
-- Fechada para anon/authenticated: so service_role le.
create or replace view public.dw_publicavel_servico as
select * from dw.faturamento_publicavel;
revoke all on public.dw_publicavel_servico from public, anon, authenticated;
grant select on public.dw_publicavel_servico to service_role;
