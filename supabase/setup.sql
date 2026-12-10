-- ============================================================
-- Mis vehículos · instalación en Supabase
-- Pega TODO este archivo en Supabase > SQL Editor > New query y pulsa Run.
-- Se puede ejecutar más de una vez sin duplicar nada.
-- Al final aparece el CÓDIGO DEL GARAJE: guárdalo, es el que se usa en la app.
-- ============================================================

create extension if not exists pg_net;
create extension if not exists pgcrypto;

-- ---------- Tablas ----------
create table if not exists public.garajes (
  id text primary key,
  created_at timestamptz not null default now()
);

create table if not exists public.garaje_miembros (
  user_id uuid primary key default auth.uid(),
  garaje_id text not null references public.garajes(id) on delete cascade,
  nombre text not null,
  created_at timestamptz not null default now()
);

create table if not exists public.vehiculos (
  id uuid primary key default gen_random_uuid(),
  garaje_id text not null references public.garajes(id) on delete cascade,
  nombre text not null,
  tipo text not null default 'Coche' check (tipo in ('Moto','Coche')),
  modelo text,
  matricula text,
  fecha_compra date,
  precio_compra numeric(10,2),
  presion_del numeric(4,2),
  presion_tras numeric(4,2),
  presion_meses int not null default 2,
  itv_aviso_meses int not null default 2,
  cadena_km int,
  cadena_recordatorio_km int,
  imagen text,
  orden int not null default 0,
  activo boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.registros (
  id uuid primary key default gen_random_uuid(),
  garaje_id text not null references public.garajes(id) on delete cascade,
  vehiculo_id uuid not null references public.vehiculos(id) on delete cascade,
  categoria text not null check (categoria in ('gasolina','taller','itv','neumaticos','presion','cadena','accesorios','impuestos')),
  fecha date not null default current_date,
  km int,
  importe numeric(10,2),
  precio_litro numeric(6,3),
  lleno boolean,
  tipo text,
  concepto text,
  proveedor text,
  resultado text,
  proxima date,
  ruedas text,
  modelo text,
  presion_del numeric(4,2),
  presion_tras numeric(4,2),
  notas text,
  factura_path text,
  factura_nombre text,
  creado_por text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists registros_vehiculo_idx on public.registros (vehiculo_id, categoria, fecha);

-- Dónde enviar la copia a Google Sheets (se rellena en el paso 3 de las instrucciones)
create table if not exists public.sync_config (
  id int primary key default 1 check (id = 1),
  url text,
  secreto text
);
insert into public.sync_config (id) values (1) on conflict (id) do nothing;

-- ---------- Permisos (cada persona solo ve su garaje) ----------
create or replace function public.mi_garaje() returns text
language sql stable security definer set search_path = public as $$
  select garaje_id from public.garaje_miembros where user_id = auth.uid()
$$;

alter table public.garajes enable row level security;
alter table public.garaje_miembros enable row level security;
alter table public.vehiculos enable row level security;
alter table public.registros enable row level security;
alter table public.sync_config enable row level security; -- sin políticas: nadie la lee desde la app

drop policy if exists garajes_ver on public.garajes;
create policy garajes_ver on public.garajes for select using (id = public.mi_garaje());

drop policy if exists miembros_ver on public.garaje_miembros;
create policy miembros_ver on public.garaje_miembros for select using (garaje_id = public.mi_garaje());
drop policy if exists miembros_editar on public.garaje_miembros;
create policy miembros_editar on public.garaje_miembros for update using (user_id = auth.uid()) with check (garaje_id = public.mi_garaje());

drop policy if exists vehiculos_todo on public.vehiculos;
create policy vehiculos_todo on public.vehiculos for all
  using (garaje_id = public.mi_garaje()) with check (garaje_id = public.mi_garaje());

drop policy if exists registros_todo on public.registros;
create policy registros_todo on public.registros for all
  using (garaje_id = public.mi_garaje()) with check (garaje_id = public.mi_garaje());

-- ---------- Crear garaje / unirse con código ----------
create or replace function public.crear_garaje(p_nombre text) returns text
language plpgsql security definer set search_path = public as $$
declare v_codigo text;
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  select garaje_id into v_codigo from garaje_miembros where user_id = auth.uid();
  if v_codigo is not null then return v_codigo; end if;
  v_codigo := upper(substr(md5(gen_random_uuid()::text), 1, 6));
  insert into garajes (id) values (v_codigo);
  insert into garaje_miembros (user_id, garaje_id, nombre) values (auth.uid(), v_codigo, p_nombre);
  return v_codigo;
end $$;

create or replace function public.unirse_garaje(p_codigo text, p_nombre text) returns text
language plpgsql security definer set search_path = public as $$
declare v_codigo text := upper(trim(p_codigo));
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  if not exists (select 1 from garajes where id = v_codigo) then raise exception 'Código no válido'; end if;
  insert into garaje_miembros (user_id, garaje_id, nombre) values (auth.uid(), v_codigo, p_nombre)
  on conflict (user_id) do update set garaje_id = excluded.garaje_id, nombre = excluded.nombre;
  return v_codigo;
end $$;

grant execute on function public.crear_garaje(text) to anon, authenticated;
grant execute on function public.unirse_garaje(text, text) to anon, authenticated;

-- Acceso de la app a las tablas (las filas las siguen limitando las políticas RLS)
grant usage on schema public to anon, authenticated;
grant select on public.garajes to authenticated;
grant select, update on public.garaje_miembros to authenticated;
grant select, insert, update, delete on public.vehiculos, public.registros to authenticated;
grant execute on function public.mi_garaje() to anon, authenticated;
-- El script de la hoja usa la clave secreta (service_role)
grant select, insert, update, delete on public.garajes, public.garaje_miembros, public.vehiculos, public.registros to service_role;

-- ---------- Fecha de modificación ----------
create or replace function public.tocar_updated_at() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists registros_updated on public.registros;
create trigger registros_updated before update on public.registros
  for each row execute function public.tocar_updated_at();

-- ---------- Archivos: imágenes de vehículos (públicas) y facturas (privadas) ----------
insert into storage.buckets (id, name, public) values ('vehiculos', 'vehiculos', true)
  on conflict (id) do nothing;
insert into storage.buckets (id, name, public) values ('facturas', 'facturas', false)
  on conflict (id) do nothing;

drop policy if exists vh_archivos_ver on storage.objects;
create policy vh_archivos_ver on storage.objects for select
  using (bucket_id in ('vehiculos','facturas') and (storage.foldername(name))[1] = public.mi_garaje());
drop policy if exists vh_archivos_subir on storage.objects;
create policy vh_archivos_subir on storage.objects for insert
  with check (bucket_id in ('vehiculos','facturas') and (storage.foldername(name))[1] = public.mi_garaje());
drop policy if exists vh_archivos_cambiar on storage.objects;
create policy vh_archivos_cambiar on storage.objects for update
  using (bucket_id in ('vehiculos','facturas') and (storage.foldername(name))[1] = public.mi_garaje());
drop policy if exists vh_archivos_borrar on storage.objects;
create policy vh_archivos_borrar on storage.objects for delete
  using (bucket_id in ('vehiculos','facturas') and (storage.foldername(name))[1] = public.mi_garaje());

-- ---------- Cambios en tiempo real (para que los dos veáis lo mismo al momento) ----------
do $$ begin
  begin alter publication supabase_realtime add table public.vehiculos; exception when others then null; end;
  begin alter publication supabase_realtime add table public.registros; exception when others then null; end;
end $$;

-- ---------- Datos históricos (la Yamaha) ----------
-- Solo se cargan si todavía no existen vehículos con estos IDs.
do $$
declare g text;
begin
  if exists (select 1 from public.vehiculos where id = 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458') then return; end if;
  g := upper(substr(md5(gen_random_uuid()::text), 1, 6));
  insert into public.garajes (id) values (g);

  insert into public.vehiculos (id, garaje_id, nombre, tipo, modelo, matricula, precio_compra, presion_del, presion_tras, presion_meses, itv_aviso_meses, cadena_km, cadena_recordatorio_km, imagen, orden) values
    ('c72e3cf9-ad12-4e44-8a7a-7376c3f59458', g, 'Yamaha', 'Moto', 'Yamaha XSR 700', '6372LGK', 5000, 2.25, 2.50, 2, 2, 500, 100, 'img/yamaha.png', 1),
    ('fe1687d2-574e-437f-b67c-df35068c8bf7', g, 'T-Roc', 'Coche', 'Volkswagen T-Roc', null, null, 2.40, 2.40, 2, 2, null, null, 'img/troc.png', 2),
    ('6da10fc8-6c3d-4e19-9f81-69c1cdf3a324', g, 'Coche nuevo', 'Coche', null, null, null, null, null, 2, 2, null, null, null, 3);

  insert into public.registros (id, garaje_id, vehiculo_id, categoria, fecha, tipo, concepto, proveedor, km, importe, resultado, proxima, notas) values
    ('5eb1894c-f35b-4514-9c68-d5f6e557c339', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'taller', '2026-02-26', 'Revisión', '1ª revisión tras la compra', null, 6530, 132.07, null, null, null),
    ('be940d2c-9e01-490d-b882-a47142f47163', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'taller', '2026-07-22', 'Reparación', 'Cambio maneta izquierda', 'Motomon', null, 159.84, null, null, null),
    ('2656943a-1a41-4d60-84f1-e6c5bc7763ca', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'taller', '2026-07-22', 'Reparación', 'Topes de caída', 'Motomon', null, null, null, null, 'Sin importe en la hoja original'),
    ('fe97f658-db7c-4590-855d-ea89ca0575d7', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'itv', '2026-05-15', null, null, null, null, 26.83, null, '2028-05-15', 'ITV a los 6 años');

  insert into public.registros (id, garaje_id, vehiculo_id, categoria, fecha, proveedor, km, importe) values
    ('3be3ab32-f252-480b-9b63-4b96733aa801', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'neumaticos', '2026-04-28', 'Subías Bnf', 6800, 305);

  insert into public.registros (id, garaje_id, vehiculo_id, categoria, fecha, km) values
    ('dbb5c97e-4e08-46f5-944c-e388dabafe4f', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'cadena', '2026-07-26', 7700),
    ('bb7bb663-1eb4-40d1-aa88-b30ae149aa6b', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'cadena', '2026-08-21', 8377),
    ('31afb0c3-e672-47fb-b6a9-8f5ceea9fe33', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'cadena', '2026-10-02', 9000),
    ('79d4ac08-eec9-4a2d-9c72-13cc17463c7d', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'cadena', '2026-10-31', 9500);

  insert into public.registros (id, garaje_id, vehiculo_id, categoria, fecha, concepto, importe) values
    ('484ab827-463f-421c-b42f-0eacc9c822aa', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2025-07-26', 'Chaqueta + protección espalda', 144.90),
    ('b695a265-4300-46cb-a5f1-774a6bed1edc', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2025-08-16', 'Casco', 211.14),
    ('30e91d38-16bd-4b8d-af59-e940c2d99073', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2025-10-25', 'Chaqueta con protección', 137.85),
    ('20af7a2e-50c0-4d7e-80f5-25b239ee7542', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-02-23', 'Casco', 193.89),
    ('7c09a31d-17ea-4418-addb-313919a8dca4', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-02-26', 'Candado rueda', 39.14),
    ('53cf93d5-3857-4223-96b3-fe4a59dbcd59', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-04-30', 'Portaequipajes GIVI', 107.76),
    ('ce933d3c-e7ce-44a3-b585-6af7e8a6e141', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-05-21', 'Maleta GIVI', 131.22),
    ('b5ffbbd9-c49f-41b8-9180-22ab0bb138ad', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-06-23', 'Intercom', 172.16),
    ('6fdb152e-5b03-46d3-8ed1-9bfc61d539c2', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-06-23', 'Soporte móvil', 36.09),
    ('9b6b7b73-e84d-4741-9fcb-4236b4b1bad2', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-07-22', 'Pantalones', 211.72),
    ('ae419469-31db-4d23-a642-2d8c24448285', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-07-26', 'Caballete', 36.59),
    ('6def7983-ec2d-4e7a-a4db-9b9381b8ef77', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-07-26', 'Jabón lavado', 13.64),
    ('62ea957f-a84b-4305-b91f-58d868664b2c', g, 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458', 'accesorios', '2026-08-22', 'Llavero, pata de cabra y palanganas', 21.80);
end $$;

-- ---------- Copia automática a Google Sheets ----------
-- Se crea DESPUÉS de cargar el histórico, que ya está en la hoja.
create or replace function public.enviar_a_hoja() returns trigger
language plpgsql security definer set search_path = public, net as $$
declare v_url text; v_secreto text;
begin
  select url, secreto into v_url, v_secreto from public.sync_config where id = 1;
  if v_url is null or v_url = '' then return null; end if;
  perform net.http_post(
    url := v_url,
    body := jsonb_build_object(
      'secreto', v_secreto,
      'tabla', TG_TABLE_NAME,
      'accion', TG_OP,
      'fila', case when TG_OP = 'DELETE' then to_jsonb(old) else to_jsonb(new) end,
      'anterior', case when TG_OP = 'UPDATE' then to_jsonb(old) else null end
    ),
    headers := '{"Content-Type": "application/json"}'::jsonb,
    timeout_milliseconds := 30000
  );
  return null;
end $$;

drop trigger if exists hoja_registros on public.registros;
create trigger hoja_registros after insert or update or delete on public.registros
  for each row execute function public.enviar_a_hoja();
drop trigger if exists hoja_vehiculos on public.vehiculos;
create trigger hoja_vehiculos after insert or update or delete on public.vehiculos
  for each row execute function public.enviar_a_hoja();

-- ---------- Tu código de garaje ----------
select id as "CÓDIGO DEL GARAJE (guárdalo)" from public.garajes
where id = (select garaje_id from public.vehiculos where id = 'c72e3cf9-ad12-4e44-8a7a-7376c3f59458');
