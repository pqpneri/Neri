-- Unigames 2020: atualiza fatos de vendas reimportadas no mesmo ID, dentro da carteira autenticada.
-- Requer SQL 36/37 e importador até 33. Não remove vendas nem altera outras carteiras.
begin;
set local lock_timeout='3s';
do $requirements$
begin
 if to_regprocedure('public.crm_personal_finish(text,bigint,boolean,integer)') is null or to_regprocedure('public.crm_unique_history1930(jsonb,jsonb)') is null then
  raise exception 'Instale primeiro o importador e o SQL 37.';
 end if;
end $requirements$;
create or replace function public.crm_import_updates_schema2020()
returns integer language plpgsql stable security definer set search_path='' as $cap$
begin
 if auth.uid() is null or not exists(select 1 from public.crm_accounts a where a.id=auth.uid() and a.active and a.can_edit and (a.role='admin' or 'clientes'=any(a.tabs))) then
  raise exception 'Sem permissão para importar' using errcode='42501';
 end if;
 return 2020;
end $cap$;

create or replace function public.crm_personal_finish2020(p_job text,p_revision bigint,p_replace boolean,p_count integer)
returns jsonb language plpgsql security definer set search_path='' as $finish$
declare v_owner uuid:=auth.uid();v_old jsonb;v_payload jsonb;v_revision bigint;v_updates jsonb;v_history jsonb;v_count integer:=0;
begin
 perform public.crm_import_updates_schema2020();
 select w.payload,w.revision into v_old,v_revision from public.crm_personal_workspaces w where w.owner=v_owner for update;
 if not found then raise exception 'Carteira não encontrada';end if;
 if v_revision is distinct from p_revision then raise exception 'A carteira mudou. Atualize e confira novamente.' using errcode='40001';end if;
 -- Capture staged corrections before the original importer removes its staged parts.
 -- Original owner key wins: a correction never transfers a sale to another client.
 with old_sales as materialized (
  select distinct on(trim(o.sale->>0)) trim(o.sale->>0) id,h.key
  from jsonb_each(coalesce(v_old->'history','{}')) h cross join lateral jsonb_array_elements(h.value) o(sale)
  order by trim(o.sale->>0),(h.key='__generic_report__'),h.key
 ), incoming as materialized (
  select trim(s.sale->>0) id,s.sale,p.part,e.seq,s.seq ord
  from public.crm_personal_parts p
  cross join lateral jsonb_array_elements(p.rows) with ordinality e(entry,seq)
  cross join lateral jsonb_array_elements(e.entry->1) with ordinality s(sale,seq)
  where p.owner=v_owner and p.job=p_job and p.category='history'
 ), selected as (
  select distinct on(i.id) i.id,i.sale,o.key from incoming i join old_sales o on o.id=i.id
  order by i.id,i.part desc,i.seq desc,i.ord desc
 ) select coalesce(jsonb_object_agg(s.id,jsonb_build_object('key',s.key,'sale',s.sale)),'{}') into v_updates from selected s;
 -- Reuse all existing validation, revision handling, client reference checks and job status.
 -- Both the original import and corrections are one transaction: a failure rolls everything back.
 perform public.crm_personal_finish(p_job,p_revision,p_replace,p_count);
 select w.payload,w.revision into v_payload,v_revision from public.crm_personal_workspaces w where w.owner=v_owner for update;
 with revised as (
  select h.key,coalesce(jsonb_agg(case when v_updates ? trim(o.sale->>0) and v_updates#>>array[trim(o.sale->>0),'key']=h.key
   then v_updates#>array[trim(o.sale->>0),'sale'] else o.sale end order by o.seq) filter(where o.sale is not null),'[]') rows
  from jsonb_each(coalesce(v_payload->'history','{}')) h left join lateral jsonb_array_elements(h.value) with ordinality o(sale,seq) on true group by h.key
 ) select coalesce(jsonb_object_agg(r.key,r.rows),'{}') into v_history from revised r;
 -- Do not silently claim success if the original importer dropped the historical owner.
 if exists(select 1 from jsonb_each(v_updates) u where not exists(
  select 1 from jsonb_array_elements(coalesce(v_history->(u.value->>'key'),'[]')) o(sale) where trim(o.sale->>0)=u.key and o.sale=u.value->'sale')) then
  raise exception 'Uma venda alterada não pôde ser mantida no cliente original. Nenhuma alteração deste envio foi confirmada.';
 end if;
 if v_history is distinct from coalesce(v_payload->'history','{}') then
  update public.crm_personal_workspaces w set payload=jsonb_set(v_payload,'{history}',v_history),revision=w.revision+1 where w.owner=v_owner returning revision into v_revision;
 end if;
 select count(*) into v_count from jsonb_object_keys(v_updates);
 return jsonb_build_object('version',2020,'revision',v_revision,'updatedSales',v_count);
end $finish$;
revoke all on function public.crm_import_updates_schema2020(),public.crm_personal_finish2020(text,bigint,boolean,integer) from public,anon;
grant execute on function public.crm_import_updates_schema2020(),public.crm_personal_finish2020(text,bigint,boolean,integer) to authenticated;
notify pgrst,'reload schema';
commit;
