-- Schema para WTDev Campus (Supabase / PostgreSQL)
-- Seguro de re-ejecutar (idempotente) en el SQL Editor de tu proyecto Supabase

-- 0. Esquema interno no expuesto por PostgREST (para funciones SECURITY DEFINER y triggers)
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- 1. Perfiles / Usuarios de la plataforma (estudiantes, profesores + flag booleano independiente de administrador)
create table if not exists public.alumnos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users(id) on delete set null,
  nombre text not null,
  email text unique not null,
  github_username text unique not null,
  rol text not null default 'estudiante' check (rol in ('estudiante', 'profesor')),
  es_admin boolean not null default false,
  estado text not null default 'activo' check (estado in ('activo', 'atrasado', 'baja')),
  nota_excepcion text,
  mvp_titulo text,
  mvp_url text,
  mvp_repo_url text,
  mvp_api_url text,
  created_at timestamptz not null default now()
);

-- Compatibilidad si las tablas ya existían de una versión anterior
alter table public.alumnos add column if not exists es_admin boolean not null default false;
alter table public.alumnos add column if not exists mvp_api_url text;

-- Validaciones de longitud en BD (idempotentes)
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'alumnos_nombre_len_chk') then
    alter table public.alumnos add constraint alumnos_nombre_len_chk check (char_length(trim(nombre)) between 2 and 80);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'alumnos_github_len_chk') then
    alter table public.alumnos add constraint alumnos_github_len_chk check (char_length(trim(github_username)) between 1 and 39);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'alumnos_email_len_chk') then
    alter table public.alumnos add constraint alumnos_email_len_chk check (char_length(trim(email)) <= 120);
  end if;
end $$;

-- 2. Agenda de Clases (conecta el banner de "Próxima clase", desbloqueo progresivo y progreso de cohorte)
create table if not exists public.clases (
  id serial primary key,
  numero integer unique not null, -- identificador único de clase (FK en entregas)
  titulo text not null,           -- convención: 'Etiqueta corta — Descripción'
  fase integer not null check (fase between 0 and 3),
  carpeta_repo text not null,     -- ej: 'clases/clase-00', 'clases/semana-01'
  fecha_programada timestamptz,
  duracion_hs numeric(3,1) default 2,
  modalidad text default '2 hs (Compacto)',
  link_llamada text,
  estado text not null default 'programada' check (estado in ('programada', 'reprogramada', 'dictada', 'cancelada')),
  desbloqueada boolean not null default false,
  completada boolean not null default false,
  nota_cambio text,
  gcal_event_id text
);

alter table public.clases add column if not exists desbloqueada boolean not null default false;
alter table public.clases add column if not exists completada boolean not null default false;

-- 3. Entregas semanales por estudiante (cruza PRs de GitHub + prórrogas/excepciones)
create table if not exists public.entregas (
  id uuid primary key default gen_random_uuid(),
  alumno_id uuid not null references public.alumnos(id) on delete cascade,
  clase_numero integer not null references public.clases(numero) on delete cascade,
  pr_number integer,
  estado text not null default 'pendiente' check (estado in ('pendiente', 'en_revision', 'aprobada', 'prorroga', 'desaprobada')),
  fecha_limite_override timestamptz,
  observacion text,
  updated_at timestamptz not null default now(),
  unique (alumno_id, clase_numero)
);

create index if not exists idx_entregas_clase_numero on public.entregas (clase_numero);

-- 4. Exámenes eliminatorios (Hitos 1, 2 y 3 — 30% oral, 40% pseudocódigo tipado en vivo, 30% entregable)
create table if not exists public.examenes (
  id uuid primary key default gen_random_uuid(),
  alumno_id uuid not null references public.alumnos(id) on delete cascade,
  hito integer not null check (hito in (1, 2, 3)),
  nota_oral numeric(4,2) check (nota_oral between 0 and 10),
  nota_live numeric(4,2) check (nota_live between 0 and 10),
  nota_entregable numeric(4,2) check (nota_entregable between 0 and 10),
  nota_final numeric(4,2) generated always as (
    round((coalesce(nota_oral,0) * 0.30 + coalesce(nota_live,0) * 0.40 + coalesce(nota_entregable,0) * 0.30)::numeric, 2)
  ) stored,
  es_recuperatorio boolean not null default false,
  estado text not null default 'pendiente' check (estado in ('pendiente', 'aprobado', 'recuperatorio', 'baja')),
  observacion text,
  updated_at timestamptz not null default now(),
  unique (alumno_id, hito, es_recuperatorio)
);

-- Funciones de trigger y autorización en esquema interno private (no expuestas por PostgREST)
create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create or replace trigger trg_entregas_updated_at
  before update on public.entregas
  for each row execute function private.set_updated_at();

create or replace trigger trg_examenes_updated_at
  before update on public.examenes
  for each row execute function private.set_updated_at();

-- Trigger automático: al registrarse cualquier usuario en auth.users, crea su perfil en public.alumnos
-- (si ya existía precargado por email, conserva su rol/es_admin y solo vincula user_id)
create or replace function private.vincular_alumno_on_auth_signup()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nombre text;
  v_github text;
begin
  v_nombre := coalesce(
    nullif(trim(new.raw_user_meta_data->>'nombre'), ''),
    split_part(new.email, '@', 1)
  );
  v_github := lower(coalesce(
    nullif(trim(new.raw_user_meta_data->>'github_username'), ''),
    split_part(new.email, '@', 1) || '-' || substr(new.id::text, 1, 6)
  ));

  -- Evitar colisión si otro usuario ya registró el mismo github_username (respetando máximo 39 caracteres)
  if exists (
    select 1 from public.alumnos
    where github_username = v_github and lower(email) <> lower(new.email)
  ) then
    v_github := left(v_github, 34) || '-' || substr(new.id::text, 1, 4);
  end if;

  insert into public.alumnos (user_id, nombre, email, github_username, rol, es_admin)
  values (new.id, v_nombre, lower(new.email), v_github, 'estudiante', false)
  on conflict (email) do update
    set user_id = excluded.user_id
    where public.alumnos.user_id is null;

  return new;
end;
$$;

create or replace trigger on_auth_user_created_vincular_alumno
  after insert on auth.users
  for each row execute function private.vincular_alumno_on_auth_signup();

-- Si el usuario ya existía en auth.users antes de insertarlo en public.alumnos
create or replace function private.vincular_auth_on_alumno_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.user_id is null then
    select id into new.user_id
    from auth.users
    where lower(email) = lower(new.email)
    limit 1;
  end if;
  return new;
end;
$$;

create or replace trigger on_alumno_insert_vincular_auth
  before insert on public.alumnos
  for each row execute function private.vincular_auth_on_alumno_insert();

-- Sincronización única por si ya había filas sin vincular antes de correr este script
update public.alumnos a
set user_id = u.id
from auth.users u
where lower(a.email) = lower(u.email)
  and a.user_id is null;

-- Habilitar Row Level Security (RLS)
alter table public.alumnos enable row level security;
alter table public.clases enable row level security;
alter table public.entregas enable row level security;
alter table public.examenes enable row level security;

-- Permisos de tabla para el rol authenticated (RLS controla qué filas ve/edita cada usuario)
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.alumnos to authenticated;
grant select, insert, update, delete on public.clases to authenticated;
grant select, insert, update, delete on public.entregas to authenticated;
grant select, insert, update, delete on public.examenes to authenticated;
grant usage, select on all sequences in schema public to authenticated;

-- Helpers de autorización en esquema private
create or replace function private.es_admin()
returns boolean
language sql
security definer
stable
set search_path = ''
as $$
  select exists (
    select 1 from public.alumnos
    where user_id = (select auth.uid()) and es_admin = true
  );
$$;

create or replace function private.es_profesor_o_admin()
returns boolean
language sql
security definer
stable
set search_path = ''
as $$
  select exists (
    select 1 from public.alumnos
    where user_id = (select auth.uid()) and (rol = 'profesor' or es_admin = true)
  );
$$;

create or replace function private.listar_proyectos_cohorte()
returns table (
  nombre text,
  github_username text,
  mvp_titulo text,
  mvp_url text,
  mvp_repo_url text,
  mvp_api_url text
)
language sql
security definer
stable
set search_path = ''
as $$
  select
    a.nombre,
    a.github_username,
    a.mvp_titulo,
    a.mvp_url,
    a.mvp_repo_url,
    a.mvp_api_url
  from public.alumnos a
  where (select auth.uid()) is not null
    and a.estado <> 'baja'
    and a.mvp_url is not null;
$$;

revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function private.es_admin() to authenticated;
grant execute on function private.es_profesor_o_admin() to authenticated;
grant execute on function private.listar_proyectos_cohorte() to authenticated;

-- Políticas RLS optimizadas (sin policies permisivas duplicadas en SELECT y con initPlan via (select ...))
-- Clases
drop policy if exists "clases_select_auth" on public.clases;
drop policy if exists "clases_staff_all" on public.clases;
drop policy if exists "clases_staff_insert" on public.clases;
drop policy if exists "clases_staff_update" on public.clases;
drop policy if exists "clases_staff_delete" on public.clases;

create policy "clases_select_auth" on public.clases
  for select to authenticated using (true);
create policy "clases_staff_insert" on public.clases
  for insert to authenticated with check ((select private.es_profesor_o_admin()));
create policy "clases_staff_update" on public.clases
  for update to authenticated
  using ((select private.es_profesor_o_admin()))
  with check ((select private.es_profesor_o_admin()));
create policy "clases_staff_delete" on public.clases
  for delete to authenticated using ((select private.es_profesor_o_admin()));

-- Alumnos
drop policy if exists "alumnos_select_self_or_staff" on public.alumnos;
drop policy if exists "alumnos_admin_all" on public.alumnos;
drop policy if exists "alumnos_admin_insert" on public.alumnos;
drop policy if exists "alumnos_admin_update" on public.alumnos;
drop policy if exists "alumnos_admin_delete" on public.alumnos;

create policy "alumnos_select_self_or_staff" on public.alumnos
  for select to authenticated
  using (user_id = (select auth.uid()) or (select private.es_profesor_o_admin()));
create policy "alumnos_admin_insert" on public.alumnos
  for insert to authenticated with check ((select private.es_admin()));
create policy "alumnos_admin_update" on public.alumnos
  for update to authenticated
  using ((select private.es_admin()))
  with check ((select private.es_admin()));
create policy "alumnos_admin_delete" on public.alumnos
  for delete to authenticated using ((select private.es_admin()));

-- Entregas
drop policy if exists "entregas_select_self_or_staff" on public.entregas;
drop policy if exists "entregas_staff_all" on public.entregas;
drop policy if exists "entregas_staff_insert" on public.entregas;
drop policy if exists "entregas_staff_update" on public.entregas;
drop policy if exists "entregas_staff_delete" on public.entregas;

create policy "entregas_select_self_or_staff" on public.entregas
  for select to authenticated
  using (
    (select private.es_profesor_o_admin())
    or alumno_id in (select id from public.alumnos where user_id = (select auth.uid()))
  );
create policy "entregas_staff_insert" on public.entregas
  for insert to authenticated with check ((select private.es_profesor_o_admin()));
create policy "entregas_staff_update" on public.entregas
  for update to authenticated
  using ((select private.es_profesor_o_admin()))
  with check ((select private.es_profesor_o_admin()));
create policy "entregas_staff_delete" on public.entregas
  for delete to authenticated using ((select private.es_profesor_o_admin()));

-- Exámenes
drop policy if exists "examenes_select_self_or_staff" on public.examenes;
drop policy if exists "examenes_staff_all" on public.examenes;
drop policy if exists "examenes_staff_insert" on public.examenes;
drop policy if exists "examenes_staff_update" on public.examenes;
drop policy if exists "examenes_staff_delete" on public.examenes;

create policy "examenes_select_self_or_staff" on public.examenes
  for select to authenticated
  using (
    (select private.es_profesor_o_admin())
    or alumno_id in (select id from public.alumnos where user_id = (select auth.uid()))
  );
create policy "examenes_staff_insert" on public.examenes
  for insert to authenticated with check ((select private.es_profesor_o_admin()));
create policy "examenes_staff_update" on public.examenes
  for update to authenticated
  using ((select private.es_profesor_o_admin()))
  with check ((select private.es_profesor_o_admin()));
create policy "examenes_staff_delete" on public.examenes
  for delete to authenticated using ((select private.es_profesor_o_admin()));

-- Vista segura para la galería de proyectos de la cohorte (security_invoker = true + sin exponer emails ni notas)
create or replace view public.proyectos_cohorte
with (security_invoker = true) as
select nombre, github_username, mvp_titulo, mvp_url, mvp_repo_url, mvp_api_url
from private.listar_proyectos_cohorte();

revoke all on public.proyectos_cohorte from anon, public;
grant select on public.proyectos_cohorte to authenticated;

-- Seed inicial de las clases (Fase 0 desbloqueada de entrada; Semanas 1 a 12 se desbloquean progresivamente)
insert into public.clases (numero, titulo, fase, carpeta_repo, estado, desbloqueada, completada) values
  (0,  'Clase 0 — Presentación, Entorno, HTML/CSS y Primer PR', 0, 'clases/clase-00', 'programada', true, false),
  (13, 'Clase 0B — Lectura de Documentación y Autodidactismo', 0, 'clases/clase-00-documentacion', 'programada', true, false),
  (1,  'Semana 1 — TypeScript: Tipos, Condicionales y Bucles', 1, 'clases/semana-01', 'programada', false, false),
  (2,  'Semana 2 — Funciones Tipadas, Interfaces, Arrays y JSON', 1, 'clases/semana-02', 'programada', false, false),
  (3,  'Semana 3 — HTTP, APIs REST y Asincronía', 1, 'clases/semana-03', 'programada', false, false),
  (4,  'Semana 4 — Examen Eliminatorio 1 + Definición de MVP', 1, 'clases/semana-04', 'programada', false, false),
  (5,  'Semana 5 — React + Vite + TypeScript + Tailwind', 2, 'clases/semana-05', 'programada', false, false),
  (6,  'Semana 6 — Arquitectura de Bases de Datos Relacionales y SQL Puro', 2, 'clases/semana-06', 'programada', false, false),
  (7,  'Semana 7 — Supabase, Custom Hooks y TanStack Query', 2, 'clases/semana-07', 'programada', false, false),
  (8,  'Semana 8 — Examen Eliminatorio 2', 2, 'clases/semana-08', 'programada', false, false),
  (9,  'Semana 9 — Autenticación, Roles, RLS y Zustand', 3, 'clases/semana-09', 'programada', false, false),
  (10, 'Semana 10 — Backend Propio en Node.js + Express + JWT', 3, 'clases/semana-10', 'programada', false, false),
  (11, 'Semana 11 — Emancipación del MVP, Deploy, Dominios y DNS', 3, 'clases/semana-11', 'programada', false, false),
  (12, 'Semana 12 — Examen Final y Defensa del MVP', 3, 'clases/semana-12', 'programada', false, false)
on conflict (numero) do nothing;
