-- =====================================================================
-- Meu Caixa: 005, Plan e itens na mesma tabela (budget_plan com uma linha por item). Rode uma vez; pode repetir.
--
-- O que faz (nenhum valor de Plan muda; o Plan da célula passa a ser a soma das suas linhas):
--   1) budget_plan ganha pos (ordem do item no pop-up) e description; as linhas atuais viram o item 0, sem descrição;
--   2) se existir a tabela budget_items (004), os itens dela passam para a budget_plan e ela é removida;
--   3) chave primária da budget_plan passa a ser (user_id, row_id, month, pos);
--   4) gatilho de compatibilidade: app antigo que manda a célula sem pos/description grava o item 0;
--   5) recria as funções do 002 e do 003 (sem budget_items; apagar com chave incompleta não apaga nada).
-- ATENÇÃO (06/12): a 1ª versão deste script fazia "apagar sem pos = célula inteira"; isso, somado ao diff do app contra a
-- foto antiga (sbSnap), apagou o Plan de uma conta. Corrigido aqui e no 002; o app também normaliza a foto (mapa.js, fix).
-- =====================================================================

alter table public.budget_plan add column if not exists pos smallint not null default 0;
alter table public.budget_plan add column if not exists description text not null default '';
do $$ begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.budget_plan'::regclass and conname = 'budget_plan_pos_check') then
    alter table public.budget_plan add constraint budget_plan_pos_check check (pos >= 0);
  end if;
end $$;

-- itens da budget_items (se houver) vão para uma tabela temporária; a budget_items sai (a FK dela prende a chave antiga)
drop table if exists pg_temp._itens;
create temp table _itens (user_id uuid, row_id bigint, month date, pos smallint, amount numeric(12,2), description text);
do $$ begin
  if to_regclass('public.budget_items') is not null then
    insert into _itens select user_id, row_id, month, pos, amount, description from public.budget_items;
    drop table public.budget_items;
  end if;
end $$;

-- chave primária com pos
do $$ begin
  if (select count(*) from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any(i.indkey)
       where i.indrelid = 'public.budget_plan'::regclass and i.indisprimary) = 3 then
    alter table public.budget_plan drop constraint budget_plan_pkey;
    alter table public.budget_plan add primary key (user_id, row_id, month, pos);
  end if;
end $$;

-- célula com itens: a linha única (total) dá lugar aos itens
delete from public.budget_plan p using (select distinct user_id, row_id, month from _itens) c
 where p.user_id = c.user_id and p.row_id = c.row_id and p.month = c.month;
insert into public.budget_plan (user_id, row_id, month, pos, planned, description)
select user_id, row_id, month, pos, amount, description from _itens;
drop table _itens;

-- compatibilidade com a versão antiga do app (manda a célula sem pos/description)
create or replace function public.budget_plan_padrao() returns trigger
language plpgsql set search_path = public as $$
begin
  new.pos := coalesce(new.pos, 0);
  new.description := coalesce(new.description, '');
  return new;
end $$;
drop trigger if exists budget_plan_padrao on public.budget_plan;
create trigger budget_plan_padrao before insert or update on public.budget_plan for each row execute function public.budget_plan_padrao();
revoke all on function public.budget_plan_padrao() from public, anon;

-- ===================== 002 (atualizado) =====================
-- =====================================================================
-- Meu Caixa: 002, funções de sincronização (rode DEPOIS do schema.sql)
--
-- Como usar: Supabase > SQL Editor > cole este arquivo inteiro > Run.
-- Pode rodar de novo sem medo (create or replace, add column if not exists, drop trigger if exists).
--
-- O que cria:
--   load_all()        devolve, em UMA chamada, todas as linhas do usuário logado (um JSON com uma lista por tabela).
--   apply_changes(p)  recebe {"upserts":{tabela:[linhas]}, "deletes":{tabela:[chaves]}} e aplica tudo numa
--                     transação: ou grava tudo ou nada. Formato produzido por lib/mapa.js (diff).
--   wipe_my_data()    apaga todos os dados do usuário logado (botão "apagar cópia da nuvem").
--   updated_at        coluna em todas as tabelas, atualizada sozinha por um gatilho a cada alteração.
--
-- Segurança: as funções são "security invoker": rodam com as permissões de quem chamou, então o RLS do
-- schema.sql continua valendo (cada pessoa só enxerga e grava as próprias linhas). O nome das tabelas vem
-- de uma lista fixa aqui dentro, nunca do JSON recebido; os valores passam por jsonb_populate_recordset
-- (tipados), então não há como injetar SQL. Visitante sem login (anon) não pode executá-las.
-- =====================================================================

-- ---------- updated_at: coluna + gatilho ----------
create or replace function public.touch_updated_at() returns trigger
language plpgsql set search_path = public as $$
begin
  new.updated_at := now();
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array[
    'cards','cashboxes','cashbox_movements','transactions','tx_reimbursements',
    'commitments','recurring_commitments','invoice_payments','budget_rows',
    'budget_plan','reconciliation','rules','categories','user_settings','push_state'
  ] loop
    execute format('alter table public.%I add column if not exists updated_at timestamptz not null default now()', t);
    execute format('drop trigger if exists touch_updated_at on public.%I', t);
    execute format('create trigger touch_updated_at before update on public.%I for each row execute function public.touch_updated_at()', t);
  end loop;
end $$;

-- ---------- load_all(): tudo do usuário, numa chamada ----------
-- Cada linha vem sem user_id, created_at e updated_at, ou seja, só as colunas que lib/mapa.js conhece.
create or replace function public.load_all() returns jsonb
language plpgsql stable security invoker set search_path = public as $$
declare
  ordem text[] := array['cards','cashboxes','cashbox_movements','transactions','tx_reimbursements',
    'commitments','recurring_commitments','invoice_payments','budget_rows','budget_plan',
    'reconciliation','rules','categories','user_settings'];
  t text; r jsonb; res jsonb := '{}'::jsonb; ob text;
begin
  if auth.uid() is null then raise exception 'não autenticado'; end if;
  foreach t in array ordem loop
    -- ordem de leitura = chave primária sem user_id (o app espera as listas em ordem crescente de id)
    select coalesce(string_agg(quote_ident(a.attname), ', ' order by a.attnum), '1') into ob
      from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any(i.indkey)
     where i.indrelid = ('public.' || quote_ident(t))::regclass and i.indisprimary and a.attname <> 'user_id';
    execute format(
      'select coalesce(jsonb_agg(to_jsonb(x) - ''user_id'' - ''created_at'' - ''updated_at'' order by %s), ''[]''::jsonb) from public.%I x', ob, t)
      into r;
    res := res || jsonb_build_object(t, r);
  end loop;
  return res;
end $$;

-- ---------- apply_changes(p): aplica só as diferenças, numa transação ----------
-- 1) upserts na ordem das chaves estrangeiras (pais antes dos filhos); 2) deletes na ordem inversa.
-- Upsert = "insere ou, se a chave já existe, atualiza" (on conflict do update).
-- user_id não vem do JSON: é sempre quem está logado (default auth.uid() e RLS).
create or replace function public.apply_changes(p jsonb) returns jsonb
language plpgsql security invoker set search_path = public as $$
declare
  ordem text[] := array['cards','cashboxes','cashbox_movements','transactions','tx_reimbursements',
    'commitments','recurring_commitments','invoice_payments','budget_rows','budget_plan',
    'reconciliation','rules','categories','user_settings'];
  t text; i int; n int;
  pk text[]; pk_sem_user text[];
  cols text; sets text; alvo text; cond text;
  ups int := 0; dels int := 0;
begin
  if auth.uid() is null then raise exception 'não autenticado'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'formato inválido: esperava um objeto'; end if;

  foreach t in array ordem loop
    if jsonb_typeof(p->'upserts'->t) = 'array' and jsonb_array_length(p->'upserts'->t) > 0 then
      select array_agg(a.attname::text order by a.attnum) into pk
        from pg_index x join pg_attribute a on a.attrelid = x.indrelid and a.attnum = any(x.indkey)
       where x.indrelid = ('public.' || t)::regclass and x.indisprimary;
      pk_sem_user := array_remove(pk, 'user_id');
      select string_agg(quote_ident(attname), ', ' order by attnum) into cols
        from pg_attribute
       where attrelid = ('public.' || t)::regclass and attnum > 0 and not attisdropped
         and attname::text not in ('user_id', 'created_at', 'updated_at');
      select string_agg(format('%1$I = excluded.%1$I', attname), ', ' order by attnum) into sets
        from pg_attribute
       where attrelid = ('public.' || t)::regclass and attnum > 0 and not attisdropped
         and attname::text <> all (pk_sem_user || array['user_id', 'created_at', 'updated_at']);
      select string_agg(quote_ident(c), ', ') into alvo from unnest(pk) c;
      execute format(
        'insert into public.%I (%s) select %s from jsonb_populate_recordset(null::public.%I, $1) '
        'on conflict (%s) do update set %s',
        t, cols, cols, t, alvo, sets)
        using p->'upserts'->t;
      get diagnostics n = row_count;
      ups := ups + n;
    end if;
  end loop;

  for i in reverse array_length(ordem, 1)..1 loop
    t := ordem[i];
    if jsonb_typeof(p->'deletes'->t) = 'array' and jsonb_array_length(p->'deletes'->t) > 0 then
      select array_agg(a.attname::text order by a.attnum) into pk
        from pg_index x join pg_attribute a on a.attrelid = x.indrelid and a.attnum = any(x.indkey)
       where x.indrelid = ('public.' || t)::regclass and x.indisprimary;
      pk_sem_user := array_remove(pk, 'user_id');
      if cardinality(pk_sem_user) = 0 then
        cond := 'true';
      else
        -- toda coluna da chave tem de bater; chave incompleta (ex.: budget_plan sem pos) não apaga nada
        select string_agg(format('d.%1$I = x.%1$I', c), ' and ') into cond from unnest(pk_sem_user) c;
      end if;
      execute format(
        'delete from public.%I d using jsonb_populate_recordset(null::public.%I, $1) x '
        'where d.user_id = auth.uid() and %s', t, t, cond)
        using p->'deletes'->t;
      get diagnostics n = row_count;
      dels := dels + n;
    end if;
  end loop;

  return jsonb_build_object('upserts', ups, 'deletes', dels);
end $$;

-- ---------- wipe_my_data(): apaga tudo do usuário logado ----------
create or replace function public.wipe_my_data() returns void
language plpgsql security invoker set search_path = public as $$
declare
  ordem text[] := array['cards','cashboxes','cashbox_movements','transactions','tx_reimbursements',
    'commitments','recurring_commitments','invoice_payments','budget_rows','budget_plan',
    'reconciliation','rules','categories','user_settings'];
  i int;
begin
  if auth.uid() is null then raise exception 'não autenticado'; end if;
  for i in reverse array_length(ordem, 1)..1 loop
    execute format('delete from public.%I where user_id = auth.uid()', ordem[i]);
  end loop;
end $$;

-- ---------- permissões: só quem está logado executa ----------
revoke all on function public.load_all(), public.apply_changes(jsonb), public.wipe_my_data(), public.touch_updated_at() from public, anon;
grant execute on function public.load_all(), public.apply_changes(jsonb), public.wipe_my_data() to authenticated;

-- Tabelas: quem está logado precisa de permissão de tabela (o RLS depois limita a linhas próprias).
-- Projetos novos do Supabase podem não conceder isso sozinhos; sem isso o load_all responde 403.
grant usage on schema public to authenticated;
do $$ declare t text; begin
  foreach t in array array['cards','cashboxes','cashbox_movements','transactions','tx_reimbursements','commitments',
    'recurring_commitments','invoice_payments','budget_rows','budget_plan','reconciliation','rules','categories','user_settings'] loop
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- CONFERÊNCIA: deve listar as 3 funções e 15 tabelas com updated_at.
-- ---------------------------------------------------------------------
select
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname in ('load_all', 'apply_changes', 'wipe_my_data')) as funcoes,
  (select count(*) from information_schema.columns
    where table_schema = 'public' and column_name = 'updated_at') as tabelas_com_updated_at;

-- ===================== 003 (atualizado) =====================
-- 003-server.sql: leitura de um usuário pelo SERVIDOR (fase B da migração para o Supabase).
-- O servidor (Vercel) usa a chave service_role, que ignora o RLS e não tem auth.uid(); por isso esta função recebe o
-- id do usuário e filtra por ele. Só o service_role executa: o app (authenticated) e o visitante (anon) não podem.
-- Rode no SQL Editor do Supabase (depois do 002). Pode rodar de novo sem problema.
-- Resultado esperado na última consulta: executa_service_role = true, executa_authenticated = false, executa_anon = false.

create or replace function public.load_all_for(p_user uuid) returns jsonb
language plpgsql stable security invoker set search_path = public as $$
declare
  ordem text[] := array['cards','cashboxes','cashbox_movements','transactions','tx_reimbursements',
    'commitments','recurring_commitments','invoice_payments','budget_rows','budget_plan',
    'reconciliation','rules','categories','user_settings'];
  t text; r jsonb; res jsonb := '{}'::jsonb; ob text;
begin
  if p_user is null then raise exception 'usuário não informado'; end if;
  foreach t in array ordem loop
    select coalesce(string_agg(quote_ident(a.attname), ', ' order by a.attnum), '1') into ob
      from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any(i.indkey)
     where i.indrelid = ('public.' || quote_ident(t))::regclass and i.indisprimary and a.attname <> 'user_id';
    execute format(
      'select coalesce(jsonb_agg(to_jsonb(x) - ''user_id'' - ''created_at'' - ''updated_at'' order by %s), ''[]''::jsonb) from public.%I x where x.user_id = $1', ob, t)
      into r using p_user;
    res := res || jsonb_build_object(t, r);
  end loop;
  return res;
end $$;

revoke all on function public.load_all_for(uuid) from public, anon, authenticated;
grant execute on function public.load_all_for(uuid) to service_role;

-- permissões de tabela do servidor (projetos novos podem não conceder sozinhos)
grant usage on schema public to service_role;
grant select on public.cards, public.cashboxes, public.cashbox_movements, public.transactions, public.tx_reimbursements,
  public.commitments, public.recurring_commitments, public.invoice_payments, public.budget_rows, public.budget_plan,
  public.reconciliation, public.rules, public.categories, public.user_settings to service_role;
grant select, insert, update, delete on public.push_state to service_role;

select
  has_function_privilege('service_role', 'public.load_all_for(uuid)', 'execute') as executa_service_role,
  has_function_privilege('authenticated', 'public.load_all_for(uuid)', 'execute') as executa_authenticated,
  has_function_privilege('anon', 'public.load_all_for(uuid)', 'execute') as executa_anon;

-- ---------------------------------------------------------------------
-- CONFERÊNCIA FINAL: budget_items_existe = false, chave_plan = 4 colunas, gatilho = 1.
-- ---------------------------------------------------------------------
select
  to_regclass('public.budget_items') is not null as budget_items_existe,
  (select count(*) from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any(i.indkey)
    where i.indrelid = 'public.budget_plan'::regclass and i.indisprimary) as chave_plan,
  (select count(*) from pg_trigger where tgrelid = 'public.budget_plan'::regclass and tgname = 'budget_plan_padrao') as gatilho;
