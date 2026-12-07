-- BORRADOR: validar contra el esquema real de EspacioDev2 antes de aplicar.
-- No contiene datos personales. Ejecutar como una migración transaccional.
begin;
create table public.finance_batches (
 id uuid primary key,
 space_id uuid not null references public.spaces(id),
 created_by uuid not null references auth.users(id),
 payload jsonb not null,
 created_at timestamptz not null default now(),
 unique(id,space_id)
);
alter table public.finance_records
 add column contributor_id uuid references auth.users(id),
 add column batch_id uuid,
 add constraint finance_record_batch_fk foreign key(batch_id,space_id) references public.finance_batches(id,space_id);
create table public.finance_batch_files (
 batch_id uuid not null,
 space_id uuid not null,
 object_path text not null unique,
 original_name text not null check(length(original_name) between 1 and 255),
 primary key(batch_id,object_path),
 foreign key(batch_id,space_id) references public.finance_batches(id,space_id)
);
create index finance_batch_space_idx on public.finance_batches(space_id);
create index finance_record_batch_idx on public.finance_records(batch_id);
create index finance_record_contributor_idx on public.finance_records(contributor_id);
alter table public.finance_batches enable row level security;
alter table public.finance_batch_files enable row level security;
revoke all on public.finance_batches,public.finance_batch_files from public,anon,authenticated;
grant select on public.finance_batches,public.finance_batch_files to authenticated;
create policy finance_batch_read on public.finance_batches for select to authenticated using (
 exists(select 1 from public.space_members m join public.spaces s on s.id=m.space_id where m.space_id=finance_batches.space_id and m.user_id=(select auth.uid()) and s.archived_at is null)
);
create policy finance_batch_files_read on public.finance_batch_files for select to authenticated using (
 exists(select 1 from public.finance_batches b where b.id=finance_batch_files.batch_id)
);
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('mi-espacio-aportes','mi-espacio-aportes',false,5242880,array['image/jpeg','image/png','image/webp','application/pdf']);
-- Path = space/user/batch/index.ext. No direct UPDATE or DELETE policy.
create policy finance_batch_upload on storage.objects for insert to authenticated with check (
 bucket_id='mi-espacio-aportes' and cardinality(storage.foldername(name))=3
 and (storage.foldername(name))[2]=(select auth.uid())::text
 and exists(select 1 from public.space_members m join public.spaces s on s.id=m.space_id where m.space_id::text=(storage.foldername(name))[1] and m.user_id=(select auth.uid()) and s.archived_at is null)
 and not exists(select 1 from public.finance_batches b where b.id::text=(storage.foldername(name))[3])
);
create policy finance_batch_download on storage.objects for select to authenticated using (
 bucket_id='mi-espacio-aportes' and (
 exists(select 1 from public.finance_batch_files f where f.object_path=name)
 or ((storage.foldername(name))[2]=(select auth.uid())::text and exists(select 1 from public.space_members m join public.spaces s on s.id=m.space_id where m.space_id::text=(storage.foldername(name))[1] and m.user_id=(select auth.uid()) and s.archived_at is null))
 )
);
-- Wrapper preserves the existing creation RPC, validation and audit.
-- The short table lock makes discovery of newly inserted IDs deterministic;
-- acceptable for a small private workspace. Verify the live RPC signature first.
create or replace function public.finance_add_batch(p_space uuid,p_batch uuid,p_lines jsonb,p_files jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid := auth.uid();
 line jsonb; f jsonb; alloc jsonb; ids uuid[]; added uuid[];
 contributor uuid; total numeric; expected numeric; day_paid date; day_start date; day_end date;
 path text; label text; existing public.finance_batches%rowtype;
begin
 if actor is null or p_batch is null or not exists(select 1 from public.space_members m join public.spaces s on s.id=m.space_id where m.space_id=p_space and m.user_id=actor and s.archived_at is null) then
  raise exception 'No tienes acceso al espacio';
 end if;
 if p_lines is null or jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines) not between 1 and 30
 or p_files is null or jsonb_typeof(p_files)<>'array' or jsonb_array_length(p_files)>5 then
  raise exception 'Cantidad de aportes o comprobantes inválida';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(p_batch::text,0));
 select * into existing from public.finance_batches where id=p_batch;
 if found then
  if existing.space_id=p_space and existing.created_by=actor and existing.payload=jsonb_build_object('lines',p_lines,'files',p_files) then return p_batch; end if;
  raise exception 'La operación ya existe con otros datos';
 end if;
 insert into public.finance_batches(id,space_id,created_by,payload) values(p_batch,p_space,actor,jsonb_build_object('lines',p_lines,'files',p_files));
 for f in select value from jsonb_array_elements(p_files) loop
  path:=f->>'path'; label:=f->>'name';
  if path is null or label is null or split_part(path,'/',1)<>p_space::text or split_part(path,'/',2)<>actor::text or split_part(path,'/',3)<>p_batch::text
     or array_length(string_to_array(path,'/'),1)<>4
     or not exists(select 1 from storage.objects o where o.bucket_id='mi-espacio-aportes' and o.name=path and o.owner_id=actor::text) then
   raise exception 'Comprobante no disponible';
  end if;
  insert into public.finance_batch_files(batch_id,space_id,object_path,original_name) values(p_batch,p_space,path,label);
 end loop;
 lock table public.finance_records in share row exclusive mode;
 for line in select value from jsonb_array_elements(p_lines) loop
  contributor:=(line->>'contributor_id')::uuid; day_paid:=(line->>'date')::date;
  day_start:=(line->>'from')::date; day_end:=(line->>'to')::date; total:=(line->>'amount')::numeric; alloc:=line->'allocations';
  if contributor is null or not exists(select 1 from public.space_members m where m.space_id=p_space and m.user_id=contributor) then raise exception 'El aportante no pertenece al espacio'; end if;
  if line->>'fund' is null or line->>'fund' not in ('fijo','secundario') or total is null or total<=0 or total>9999999999.99 or total<>round(total,2) or day_paid is null or day_start is null or day_end is null or day_start>day_end or length(coalesce(line->>'note',''))>1200 then raise exception 'Aporte inválido'; end if;
  if alloc is null or jsonb_typeof(alloc)<>'array' or jsonb_array_length(alloc) not between 1 and 74 then raise exception 'Distribución inválida'; end if;
  if exists(select 1 from jsonb_array_elements(alloc) a where a->>'date' is null or (a->>'date')::date not between day_start and day_end or a->>'amount' is null or (a->>'amount')::numeric<=0 or (a->>'amount')::numeric<>round((a->>'amount')::numeric,2)) then raise exception 'Periodo o monto inválido'; end if;
  if (select count(distinct a->>'date') from jsonb_array_elements(alloc) a)<>jsonb_array_length(alloc) then raise exception 'Periodos duplicados'; end if;
  select sum((a->>'amount')::numeric) into expected from jsonb_array_elements(alloc) a;
  if expected is distinct from total then raise exception 'Los importes no cuadran'; end if;
  select coalesce(array_agg(r.id),'{}'::uuid[]) into ids from public.finance_records r where r.space_id=p_space and r.created_by=actor;
  perform public.finance_add_record(p_space=>p_space,p_kind=>'aporte',p_savings_type=>line->>'fund',p_amount=>total,p_date=>day_paid,p_start=>day_start,p_end=>day_end,p_allocations=>alloc,p_evidence=>null,p_note=>coalesce(line->>'note',''));
  select array_agg(r.id) into added from public.finance_records r where r.space_id=p_space and r.created_by=actor and not(r.id=any(ids));
  if coalesce(cardinality(added),0)<>1 then raise exception 'No se pudo identificar el aporte creado'; end if;
  update public.finance_records set contributor_id=contributor,batch_id=p_batch where id=added[1];
 end loop;
 return p_batch;
end
$$;
revoke all on function public.finance_add_batch(uuid,uuid,jsonb,jsonb) from public,anon;
grant execute on function public.finance_add_batch(uuid,uuid,jsonb,jsonb) to authenticated;
commit;
