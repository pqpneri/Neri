-- Unigames 1870. Permite metadados de desconto na própria venda.
-- Requer o importador configurado até 33-vendas-genericas-relatorios.sql.
-- Não remove vendas, clientes nem altera totais financeiros.
begin;
set local lock_timeout='3s';
do $migration$
declare definition text;
begin
 if to_regprocedure('public.crm_personal_finish_core30(text,bigint,boolean,integer)') is null then
  raise exception 'Execute primeiro as configurações de importação até 33-vendas-genericas-relatorios.sql';
 end if;
 definition:=pg_get_functiondef('public.crm_personal_finish_core30(text,bigint,boolean,integer)'::regprocedure);
 if strpos(definition,'jsonb_array_length(item.sale)<>8')>0 then
  definition:=replace(definition,'jsonb_array_length(item.sale)<>8','jsonb_array_length(item.sale) not in (8,9)');
  definition:=replace(definition,
   'or jsonb_typeof(item.sale->6)<>''array'' end)',
   'or jsonb_typeof(item.sale->6)<>''array'' or (jsonb_array_length(item.sale)=9 and case when coalesce(jsonb_typeof(item.sale->8),'''')<>''object'' then true when coalesce(jsonb_typeof(item.sale#>''{8,discount1870,cents}''),'''')<>''number'' then true else (item.sale#>>''{8,discount1870,cents}'')::numeric<0 or (item.sale#>>''{8,discount1870,cents}'')::numeric>100000000000 or trunc((item.sale#>>''{8,discount1870,cents}'')::numeric)<>(item.sale#>>''{8,discount1870,cents}'')::numeric end) end)');
  if strpos(definition,'{8,discount1870,cents}')=0 then raise exception 'Validação não reconhecida. Nenhuma alteração aplicada.';end if;
  execute definition;
 elsif strpos(definition,'{8,discount1870,cents}')=0 then
  raise exception 'Versão do importador não reconhecida. Nenhuma alteração aplicada.';
 end if;
end;
$migration$;
create or replace function public.crm_discount_schema1870()
returns integer language plpgsql stable security definer set search_path='' as $capability$
begin
 if auth.uid() is null or not exists(select 1 from public.crm_accounts a where a.id=auth.uid() and a.active and a.can_edit and (a.role='admin' or 'clientes'=any(a.tabs))) then
  raise exception 'Sem permissão para importar' using errcode='42501';
 end if;
 return 1870;
end;
$capability$;
revoke all on function public.crm_discount_schema1870() from public,anon;
grant execute on function public.crm_discount_schema1870() to authenticated;
notify pgrst,'reload schema';
commit;
