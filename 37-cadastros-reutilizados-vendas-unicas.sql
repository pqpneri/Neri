-- UNIGAMES 1930. Execute inteiro, após SQL 33 e 36.
-- Reutiliza cadastros verificados e garante um ID de venda por carteira.
-- Não altera outras carteiras durante a instalação; não cria cópias de clientes.
begin;
set local lock_timeout='3s';
do $precondition$ begin
 if to_regprocedure('public.crm_compact_client(jsonb,uuid,boolean)') is null
 or to_regprocedure('public.crm_discount_schema1870()') is null then
  raise exception 'Instale primeiro as configurações até 33 e depois 36-descontos-na-venda.sql';
 end if;
 if to_regprocedure('public.crm_verify_import_clients_before1930(jsonb)') is null then
  alter function public.crm_verify_import_clients(jsonb) rename to crm_verify_import_clients_before1930;
 end if;
end $precondition$;
revoke all on function public.crm_verify_import_clients_before1930(jsonb) from public,anon,authenticated;

-- Autorizações curtas da conferência: somente identidade, chave e hash do registro.
create table if not exists public.crm_import_refs1930(
 owner uuid not null references auth.users(id) on delete cascade,
 client_key text not null, identity text not null, row_hash text not null,
 expires_at timestamptz not null,primary key(owner,client_key,identity)
);
alter table public.crm_import_refs1930 enable row level security;
revoke all on public.crm_import_refs1930 from public,anon,authenticated;
create index if not exists crm_import_refs1930_expiry on public.crm_import_refs1930(owner,expires_at);

create or replace function public.crm_verify_import_clients(p_clients jsonb)
returns jsonb language plpgsql security definer set search_path='' as $verify$
declare v_owner uuid:=auth.uid();v_result jsonb;v_rows jsonb;v_prepared jsonb;v_reused integer;
begin
 if not exists(select 1 from public.crm_accounts a where a.id=v_owner and a.active and a.can_edit and (a.role='admin' or 'clientes'=any(a.tabs))) then raise exception 'Sem permissão para importar' using errcode='42501';end if;
 v_result:=public.crm_verify_import_clients_before1930(p_clients);
 with own as materialized (
  select distinct on (c.row->>11) c.row->>11 ident,c.row
  from public.crm_personal_workspaces w cross join lateral jsonb_array_elements(coalesce(w.payload->'clients','[]')||coalesce(w.payload#>'{state,x}','[]')) c(row)
  where w.owner=v_owner and c.row->>11 is not null order by c.row->>11,c.row->>9
 ), incoming as (
  select c.row,c.seq,public.crm_client_identity(c.row,v_owner) ident
  from jsonb_array_elements(v_result->'clients') with ordinality c(row,seq)
 ), prepared as (
  select i.seq,d.identity,case when d.identity is null then i.row else
   jsonb_set(jsonb_set(jsonb_set(jsonb_set(
    case when jsonb_array_length(i.row)=10 then i.row||'""'::jsonb else i.row end,
    '{0}',case when nullif(o.row->>0,'') is not null then o.row->0 when nullif(d.name,'') is null then coalesce(i.row->0,'null'::jsonb) else 'null'::jsonb end),
    '{1}',case when nullif(o.row->>1,'') is not null then o.row->1 when nullif(d.phone,'') is null then coalesce(i.row->1,'null'::jsonb) else 'null'::jsonb end),
    '{6}',case when nullif(o.row->>6,'') is not null then o.row->6 when nullif(d.document,'') is null then coalesce(i.row->6,'null'::jsonb) else 'null'::jsonb end),
    '{11}',to_jsonb(i.ident),true) end row
  from incoming i left join public.crm_client_directory d on d.identity=i.ident left join own o on o.ident=i.ident
 ) select coalesce(jsonb_agg(p.row order by p.seq),'[]'),count(*) filter(where p.identity is not null) into v_rows,v_reused from prepared p;
 delete from public.crm_import_refs1930 r where r.owner=v_owner and r.expires_at<now();
 insert into public.crm_import_refs1930(owner,client_key,identity,row_hash,expires_at)
 select v_owner,c.row->>9,c.row->>11,md5(c.row::text),now()+interval '2 hours' from jsonb_array_elements(v_rows)c(row) where c.row->>11 is not null
 on conflict(owner,client_key,identity) do update set row_hash=excluded.row_hash,expires_at=excluded.expires_at;
 return v_result||jsonb_build_object('clients',v_rows,'matched',greatest(coalesce((v_result->>'matched')::integer,0),v_reused),'directoryReused1930',v_reused);
end $verify$;

create or replace function public.crm_personal_batch(p_job text,p_category text,p_part integer,p_rows jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare v_checked jsonb;v_owner uuid:=auth.uid();
begin
  if not exists(select 1 from public.crm_accounts a where a.id=v_owner and a.active and a.can_edit and (a.role='admin' or 'clientes'=any(a.tabs))) then
    raise exception 'Sem permissão para importar' using errcode='42501';
  end if;
  if p_job is null or length(p_job)>100 or p_category is null or p_category not in ('clients','history','reviews') or p_part is null or p_part<0 or jsonb_typeof(p_rows) is distinct from 'array' or octet_length(p_rows::text)>120000 then raise exception 'Lote inválido';end if;
  if p_category='clients' then
    if exists(select 1 from jsonb_array_elements(p_rows) as inp(client) where
      case when jsonb_typeof(inp.client)='array' then jsonb_array_length(inp.client)<10 or upper(trim(coalesce(inp.client->>0,'')))='CLIENTES UNIGAMES' or (inp.client->>11 is not null and not exists(select 1 from public.crm_import_refs1930 r where r.owner=v_owner and r.client_key=inp.client->>9 and r.identity=inp.client->>11 and r.row_hash=md5(inp.client::text) and r.expires_at>now())) else true end
    ) then raise exception 'Cadastro inválido ou referência não conferida para esta conta. Analise novamente os arquivos.';end if;
    select coalesce(jsonb_agg(public.crm_compact_client(inp.client,v_owner,false) order by inp.seq),'[]') into v_checked
    from jsonb_array_elements(p_rows) with ordinality as inp(client,seq);
  elsif p_category='reviews' then
 if exists(select 1 from jsonb_array_elements(p_rows) item(row) where
  case when jsonb_typeof(item.row)='array' then jsonb_array_length(item.row)<>2 or jsonb_typeof(item.row->0)<>'string' or jsonb_typeof(item.row->1)<>'string' or length(item.row->>1)>16000 or coalesce(item.row->>0,'')='' else true end)
 then raise exception 'Observação de importação inválida';end if;
 v_checked:=p_rows;
 else v_checked:=p_rows;end if;
  insert into public.crm_personal_parts(owner,job,category,part,rows) values(v_owner,p_job,p_category,p_part,v_checked)
  on conflict(owner,job,category,part) do update set rows=excluded.rows;
end $$;


create or replace function public.crm_unique_history1930(p_history jsonb,p_old jsonb)
returns jsonb language sql immutable set search_path='' as $unique$
 with all_sales as materialized (
  select h.key,s.row,s.seq,coalesce(nullif(trim(s.row->>0),''),'missing:'||h.key||':'||s.seq) id
  from jsonb_each(coalesce(p_history,'{}')) h cross join lateral jsonb_array_elements(h.value) with ordinality s(row,seq)
 ), prior as materialized (
  select distinct on(s.row->>0) s.row->>0 id,h.key
  from jsonb_each(coalesce(p_old,'{}')) h cross join lateral jsonb_array_elements(h.value) with ordinality s(row,seq)
  where coalesce(s.row->>0,'')<>'' order by s.row->>0,(h.key='__generic_report__'),h.key,s.seq
 ), ranked as (
  select a.*,row_number() over(partition by a.id order by
   (a.key=p.key and a.key<>'__generic_report__') desc nulls last,
   (a.key<>'__generic_report__') desc,(a.key=p.key) desc nulls last,a.key,a.seq) rn
  from all_sales a left join prior p on p.id=a.id
 ), selected as (
  select r.key,r.seq,r.row from ranked r where r.rn=1
 ), groups as (
  select s.key,jsonb_agg(s.row order by s.seq) rows from selected s group by s.key
 ) select coalesce(jsonb_object_agg(h.key,coalesce(g.rows,'[]')),'{}') from jsonb_each(coalesce(p_history,'{}')) h left join groups g on g.key=h.key
$unique$;
revoke all on function public.crm_unique_history1930(jsonb,jsonb) from public,anon,authenticated;

create or replace function public.crm_wallet_unique_trigger1930() returns trigger
language plpgsql security definer set search_path='' as $guard$
declare v_hist jsonb;v_old jsonb;v_rows jsonb;k text;
begin
 v_hist:=coalesce(new.payload->'history','{}');
 if tg_op='UPDATE' and v_hist=coalesce(old.payload->'history','{}') then return new;end if;
 if jsonb_typeof(v_hist)<>'object' or exists(select 1 from jsonb_each(v_hist) h where jsonb_typeof(h.value)<>'array') then raise exception 'Histórico inválido';end if;
 v_old:=case when tg_op='UPDATE' then coalesce(old.payload->'history','{}') else '{}'::jsonb end;
 v_hist:=public.crm_unique_history1930(v_hist,v_old);
 new.payload:=jsonb_set(new.payload,'{history}',v_hist);
 foreach k in array array['clients','x'] loop
  v_rows:=case when k='clients' then coalesce(new.payload->'clients','[]') else coalesce(new.payload#>'{state,x}','[]') end;
  with totals as materialized (
   select h.key,count(*) purchases,sum((s.row->>5)::numeric) total,
    jsonb_agg(s.row order by to_date(s.row->>1,'DD/MM/YYYY') desc,s.row->>0 desc) orders
   from jsonb_each(v_hist) h cross join lateral jsonb_array_elements(h.value) s(row)
   where lower(s.row->>2) in ('finalizado','finalizada','pago','paga','concluido','concluida') group by h.key
  ), revised as (
   select c.seq,case when not(v_hist ? (c.row->>9)) then c.row
    when t.key is null then jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c.row,'{3}','""'),'{4}','0'),'{5}','""'),'{7}','0'),'{8}','0')
    else jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c.row,
     '{3}',t.orders#>'{0,1}'),'{4}',t.orders#>'{0,5}'),
     '{5}',to_jsonb(coalesce((select string_agg(i.row->>0,'; ' order by i.seq) from jsonb_array_elements(t.orders#>'{0,6}') with ordinality i(row,seq)),''))),
     '{7}',to_jsonb(t.purchases)),'{8}',to_jsonb(t.total)),'{2}',coalesce(t.orders#>'{0,3}',c.row->2)) end as row
   from jsonb_array_elements(v_rows) with ordinality c(row,seq) left join totals t on t.key=c.row->>9
  ) select coalesce(jsonb_agg(r.row order by r.seq),'[]') into v_rows from revised r;
  if k='clients' then new.payload:=jsonb_set(new.payload,'{clients}',v_rows);else new.payload:=jsonb_set(new.payload,'{state,x}',v_rows);end if;
 end loop;
 return new;
end $guard$;
revoke all on function public.crm_wallet_unique_trigger1930() from public,anon,authenticated;
drop trigger if exists z_wallet_unique1930 on public.crm_personal_workspaces;
create trigger z_wallet_unique1930 before insert or update of payload on public.crm_personal_workspaces for each row execute function public.crm_wallet_unique_trigger1930();

-- Executado antes da importação: valida a revisão e corrige apenas a carteira autenticada, quando necessário.
create or replace function public.crm_wallet_integrity1930(p_revision bigint,p_cleanup boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $integrity$
declare v_owner uuid:=auth.uid();v_payload jsonb;v_revision bigint;v_before bigint;v_after bigint;v_history jsonb;
begin
 if not exists(select 1 from public.crm_accounts a where a.id=v_owner and a.active and a.can_edit and (a.role='admin' or 'clientes'=any(a.tabs))) then raise exception 'Sem permissão para importar' using errcode='42501';end if;
 select w.payload,w.revision into v_payload,v_revision from public.crm_personal_workspaces w where w.owner=v_owner for update;
 if not found then raise exception 'Carteira não encontrada';end if;
 if v_revision is distinct from p_revision then raise exception 'A carteira mudou. Atualize os dados e tente novamente.' using errcode='40001';end if;
 if p_cleanup then
  v_history:=public.crm_unique_history1930(coalesce(v_payload->'history','{}'),coalesce(v_payload->'history','{}'));
  select coalesce(sum(jsonb_array_length(h.value)),0) into v_before from jsonb_each(coalesce(v_payload->'history','{}')) h;
  select coalesce(sum(jsonb_array_length(h.value)),0) into v_after from jsonb_each(v_history) h;
  if v_before>v_after then
   update public.crm_personal_workspaces w set payload=jsonb_set(v_payload,'{history}',v_history),revision=w.revision+1 where w.owner=v_owner returning revision into v_revision;
  end if;
 end if;
 return jsonb_build_object('version',1930,'revision',v_revision,'duplicatesRemoved',coalesce(v_before-v_after,0));
end $integrity$;
revoke all on function public.crm_wallet_integrity1930(bigint,boolean),public.crm_verify_import_clients(jsonb),public.crm_personal_batch(text,text,integer,jsonb) from public,anon,authenticated;
grant execute on function public.crm_wallet_integrity1930(bigint,boolean),public.crm_verify_import_clients(jsonb),public.crm_personal_batch(text,text,integer,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
