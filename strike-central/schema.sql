-- =====================================================================
-- Strike Details Estética Automotiva · Banco de Dados de Clientes
-- Espelho do que está no Supabase (conferido em 02/12/2026).
--
-- Este arquivo é a fonte de verdade do controle de acesso do /cadastro
-- e do /painel. Não contém segredo nenhum: pode ficar versionado.
-- Rodar de novo é seguro (idempotente). Supabase > SQL Editor > Run.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Tabelas
-- ---------------------------------------------------------------------
do $$ begin
  create type public.lead_status as enum ('novo','em_contato','encaminhado','convertido','perdido');
exception when duplicate_object then null; end $$;

create table if not exists public.autorizados (
  id          uuid primary key default gen_random_uuid(),
  nome        text not null,
  empresa     text,
  whatsapp    text,                       -- 55 + DDD + número (formato wa.me)
  email       text,
  cidade      text not null,
  uf          char(2) not null,
  lat         double precision,
  lng         double precision,
  matriz      boolean not null default false,
  ativo       boolean not null default true,
  observacoes text,
  created_at  timestamptz not null default now()
);

create table if not exists public.leads (
  id                 uuid primary key default gen_random_uuid(),
  nome               text not null,
  whatsapp           text not null,       -- regras em telefone.js
  email              text,
  uf                 char(2) not null,
  cidade             text not null,
  endereco           text,
  veiculo            text,
  servico_interesse  text,
  observacoes        text,
  nota_interna       text,
  origem             text,
  status             public.lead_status not null default 'novo',
  autorizado_id      uuid references public.autorizados(id) on delete set null,
  atribuido_em       timestamptz,
  atribuido_por      uuid references auth.users(id),
  consentimento_lgpd boolean not null default false,
  consentimento_em   timestamptz not null default now(),
  created_at         timestamptz not null default now(),
  placa              text,
  quilometragem      integer             -- 0 = zero km (protocolo diferente)
);

create table if not exists public.historico (
  id         bigserial primary key,
  lead_id    uuid references public.leads(id) on delete cascade,
  usuario_id uuid references auth.users(id),   -- nulo = evento automático do sistema
  acao       text not null,
  detalhe    text,
  created_at timestamptz not null default now()
);

create index if not exists idx_leads_criado          on public.leads (created_at desc);
create index if not exists idx_leads_status          on public.leads (status);
create index if not exists idx_leads_uf              on public.leads (uf);
create index if not exists idx_leads_autorizado_id   on public.leads (autorizado_id);
create index if not exists idx_leads_atribuido_por   on public.leads (atribuido_por);
create index if not exists idx_autorizados_uf        on public.autorizados (uf) where ativo;
create index if not exists idx_historico_lead        on public.historico (lead_id, created_at desc);
create index if not exists idx_historico_usuario_id  on public.historico (usuario_id);

do $$ begin
  alter table public.leads add constraint leads_quilometragem_valida
    check (quilometragem is null or quilometragem between 0 and 2000000);
exception when duplicate_object then null; end $$;

-- Data e autor do encaminhamento
create or replace function public.set_atribuicao()
 returns trigger language plpgsql security definer set search_path to 'public'
as $f$
begin
  if new.autorizado_id is distinct from old.autorizado_id then
    new.atribuido_em  := case when new.autorizado_id is null then null else now() end;
    new.atribuido_por := auth.uid();
  end if;
  return new;
end $f$;
drop trigger if exists trg_set_atribuicao on public.leads;
create trigger trg_set_atribuicao before update on public.leads
  for each row execute function public.set_atribuicao();

-- ---------------------------------------------------------------------
-- Privilégios e RLS
--   anon (cadastro público): só INSERE, e só as colunas do formulário.
--   authenticated (painel): só as contas criadas à mão no Supabase.
--   "Enable signup" fica DESLIGADO (conferido em 02/12/2026).
-- ---------------------------------------------------------------------
revoke all on public.leads, public.autorizados, public.historico from anon;
grant insert (nome, whatsapp, email, uf, cidade, endereco, veiculo, placa, quilometragem,
              servico_interesse, observacoes, origem, consentimento_lgpd) on public.leads to anon;
grant select, insert, update, delete on public.leads, public.autorizados to authenticated;
grant select, insert on public.historico to authenticated;

alter table public.leads       enable row level security;
alter table public.autorizados enable row level security;
alter table public.historico   enable row level security;

drop policy if exists "site publico cadastra lead" on public.leads;
create policy "site publico cadastra lead" on public.leads for insert to anon
  with check (consentimento_lgpd = true and length(nome) between 2 and 120 and length(whatsapp) between 8 and 30);

drop policy if exists "equipe gerencia leads" on public.leads;
create policy "equipe gerencia leads" on public.leads for all to authenticated using (true) with check (true);

drop policy if exists "equipe gerencia autorizados" on public.autorizados;
create policy "equipe gerencia autorizados" on public.autorizados for all to authenticated using (true) with check (true);

-- =====================================================================
-- Melhorias de 02/12/2026 (validação, histórico só-adição, lixeira,
-- fechou serviço automático, mesclar duplicados, atualização ao vivo)
-- =====================================================================

-- 1. Validação no servidor (o cadastro público fala direto com a API)
do $$ begin
  alter table public.leads add constraint leads_uf_valida
    check (uf in ('AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG',
                  'PA','PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO'));
exception when duplicate_object then null; end $$;

do $$ begin
  alter table public.autorizados add constraint autorizados_uf_valida
    check (uf in ('AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG',
                  'PA','PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO'));
exception when duplicate_object then null; end $$;

do $$ begin
  alter table public.leads add constraint leads_tamanhos check (
    length(nome)                     between 2 and 120 and
    length(whatsapp)                 between 10 and 15 and
    (email             is null or length(email)             <= 160) and
    (cidade            is null or length(cidade)            <= 90)  and
    (endereco          is null or length(endereco)          <= 200) and
    (veiculo           is null or length(veiculo)           <= 90)  and
    (placa             is null or length(placa)             <= 10)  and
    (servico_interesse is null or length(servico_interesse) <= 90)  and
    (observacoes       is null or length(observacoes)       <= 1000) and
    (origem            is null or length(origem)            <= 60)  and
    (nota_interna      is null or length(nota_interna)      <= 4000)
  );
exception when duplicate_object then null; end $$;

do $$ begin
  alter table public.leads add constraint leads_whatsapp_numerico check (whatsapp ~ '^[0-9]+$');
exception when duplicate_object then null; end $$;

do $$ begin
  alter table public.leads add constraint leads_consentimento check (consentimento_lgpd = true);
exception when duplicate_object then null; end $$;

-- TRUNCATE passa por cima do RLS: ninguém do app precisa dele.
revoke truncate on public.leads, public.autorizados, public.historico from authenticated, anon;

-- 2. Histórico: só adiciona, sempre em nome de quem está logado.
--    usuario_id nulo = evento automático do sistema.
drop policy if exists "equipe gerencia historico" on public.historico;
drop policy if exists "equipe le historico"       on public.historico;
drop policy if exists "equipe grava historico"    on public.historico;
create policy "equipe le historico" on public.historico
  for select to authenticated using (true);
create policy "equipe grava historico" on public.historico
  for insert to authenticated with check (usuario_id = auth.uid());
revoke update, delete on public.historico from authenticated, anon;

-- 3. Lixeira
alter table public.leads       add column if not exists excluido_em  timestamptz;
alter table public.leads       add column if not exists excluido_por uuid references auth.users(id);
alter table public.autorizados add column if not exists excluido_em  timestamptz;
alter table public.autorizados add column if not exists excluido_por uuid references auth.users(id);

-- "Puxar do cadastro" do /protocolo ignora o que está na lixeira
create or replace function public.sd_cadastros_recentes(dias integer default 45)
 returns table(id uuid, nome text, whatsapp text, email text, uf text, cidade text, endereco text,
               veiculo text, placa text, quilometragem integer, servico_interesse text,
               observacoes text, created_at timestamptz)
 language plpgsql stable security definer set search_path to ''
as $f$
begin
  if not privado.sd_acesso_ok() then return; end if;
  return query
    select l.id, l.nome, l.whatsapp, l.email, l.uf::text, l.cidade, l.endereco, l.veiculo, l.placa, l.quilometragem,
           l.servico_interesse, l.observacoes, l.created_at
      from public.leads l
     where l.excluido_em is null
       and l.created_at > now() - make_interval(days => least(greatest(coalesce(dias, 45), 1), 365))
     order by l.created_at desc
     limit 200;
end $f$;

-- 4. Chaves de comparação
--    Telefone: DDD + 8 últimos dígitos (pega com e sem o 9 extra).
--    Internacional (00...): número inteiro.
create or replace function privado.tel_chave(v text)
 returns text language sql immutable set search_path to ''
as $f$
  select case
    when d like '00%' and length(d) >= 10 then d
    when length(d2) in (10, 11) then left(d2, 2) || right(d2, 8)
    else null end
  from (select regexp_replace(coalesce(v, ''), '\D', '', 'g') d) a,
  lateral (select case when length(ltrim(a.d, '0')) > 11 and ltrim(a.d, '0') like '55%'
                       then substr(ltrim(a.d, '0'), 3) else ltrim(a.d, '0') end d2) b;
$f$;

create or replace function privado.placa_chave(v text)
 returns text language sql immutable set search_path to ''
as $f$
  select nullif(upper(regexp_replace(coalesce(v, ''), '[^A-Za-z0-9]', '', 'g')), '');
$f$;

-- 5. Fechou serviço automático
create or replace function privado.lead_fechou(p_tel text, p_placa text, p_detalhe text, p_quando timestamptz)
 returns integer language plpgsql security definer set search_path to ''
as $f$
declare tk text := privado.tel_chave(p_tel);
        pk text := privado.placa_chave(p_placa);
        n  integer := 0;
        r  record;
begin
  if tk is null and (pk is null or length(pk) <> 7) then return 0; end if;
  for r in
    update public.leads l set status = 'convertido'
     where l.excluido_em is null
       and l.status <> 'convertido'
       and ( (tk is not null and privado.tel_chave(l.whatsapp) = tk)
          or (pk is not null and length(pk) = 7 and privado.placa_chave(l.placa) = pk) )
    returning l.id, l.created_at
  loop
    insert into public.historico (lead_id, usuario_id, acao, detalhe, created_at)
    values (r.id, null, 'Fechou serviço', p_detalhe, coalesce(p_quando, now()));
    n := n + 1;
  end loop;
  return n;
end $f$;

create or replace function privado.trg_agenda_fechou()
 returns trigger language plpgsql security definer set search_path to ''
as $f$
begin
  if new.excluido_em is null and coalesce(new.status, '') <> 'cancelado' and coalesce(new.tel, '') <> '' then
    perform privado.lead_fechou(new.tel, null,
      'Entrou na agenda' || case when new.data is not null then ' (' || to_char(new.data::date, 'DD/MM/YYYY') || ')' else '' end,
      now());
  end if;
  return new;
exception when others then
  raise warning 'lead_fechou (agenda): %', sqlerrm;
  return new;
end $f$;

create or replace function privado.trg_placa_fechou()
 returns trigger language plpgsql security definer set search_path to ''
as $f$
begin
  if new.excluido_em is null and coalesce(new.placa, '') <> '' then
    perform privado.lead_fechou(null, new.placa,
      case when tg_table_name = 'sd_protocolos' then 'Protocolo lançado · ' else 'Veículo entrou na loja · ' end
        || privado.placa_chave(new.placa),
      now());
  end if;
  return new;
exception when others then
  raise warning 'lead_fechou (placa): %', sqlerrm;
  return new;
end $f$;

drop trigger if exists lead_fechou on public.sd_agenda;
create trigger lead_fechou after insert or update of tel, status, excluido_em on public.sd_agenda
  for each row execute function privado.trg_agenda_fechou();

drop trigger if exists lead_fechou on public.sd_atendimentos;
create trigger lead_fechou after insert or update of placa, excluido_em on public.sd_atendimentos
  for each row execute function privado.trg_placa_fechou();

drop trigger if exists lead_fechou on public.sd_protocolos;
create trigger lead_fechou after insert or update of placa, excluido_em on public.sd_protocolos
  for each row execute function privado.trg_placa_fechou();

revoke all on function privado.lead_fechou(text, text, text, timestamptz) from public, anon, authenticated;

-- 6. Mesclar cadastros duplicados
--    Fica o cadastro mais recente; campos vazios são completados pelo outro;
--    o histórico do outro passa para o que fica; o outro vai para a lixeira.
create or replace function public.leads_mesclar(a uuid, b uuid)
 returns uuid language plpgsql security definer set search_path to ''
as $f$
declare fica public.leads; sai public.leads; uid uuid := auth.uid();
        ordem text[] := array['novo','perdido','em_contato','encaminhado','convertido'];
begin
  if uid is null then raise exception 'sem login'; end if;
  if a = b then raise exception 'mesmo cadastro'; end if;
  select * into fica from public.leads where id in (a, b) and excluido_em is null order by created_at desc limit 1;
  select * into sai  from public.leads where id in (a, b) and excluido_em is null and id <> fica.id;
  if fica.id is null or sai.id is null then raise exception 'cadastro não encontrado'; end if;

  update public.leads set
    email             = coalesce(nullif(fica.email, ''), sai.email),
    endereco          = coalesce(nullif(fica.endereco, ''), sai.endereco),
    veiculo           = coalesce(nullif(fica.veiculo, ''), sai.veiculo),
    placa             = coalesce(nullif(fica.placa, ''), sai.placa),
    quilometragem     = coalesce(fica.quilometragem, sai.quilometragem),
    servico_interesse = coalesce(nullif(fica.servico_interesse, ''), sai.servico_interesse),
    observacoes       = left(case when coalesce(sai.observacoes, '') = '' or sai.observacoes = fica.observacoes then fica.observacoes
                                  when coalesce(fica.observacoes, '') = '' then sai.observacoes
                                  else fica.observacoes || E'\n' || sai.observacoes end, 1000),
    nota_interna      = left(case when coalesce(sai.nota_interna, '') = '' or sai.nota_interna = fica.nota_interna then fica.nota_interna
                                  when coalesce(fica.nota_interna, '') = '' then sai.nota_interna
                                  else fica.nota_interna || E'\n' || sai.nota_interna end, 4000),
    autorizado_id     = coalesce(fica.autorizado_id, sai.autorizado_id),
    status            = (case when array_position(ordem, sai.status::text) > array_position(ordem, fica.status::text)
                              then sai.status else fica.status end)
  where id = fica.id;

  update public.historico set lead_id = fica.id where lead_id = sai.id;
  update public.leads set excluido_em = now(), excluido_por = uid where id = sai.id;

  insert into public.historico (lead_id, usuario_id, acao, detalhe)
  values (fica.id, uid, 'Mesclado', 'Cadastro duplicado de ' || to_char(sai.created_at at time zone 'America/Porto_Velho', 'DD/MM/YYYY') || ' juntado a este');
  return fica.id;
end $f$;

revoke all on function public.leads_mesclar(uuid, uuid) from public, anon;
grant execute on function public.leads_mesclar(uuid, uuid) to authenticated;

-- 7. Atualização ao vivo no painel
do $$ begin
  alter publication supabase_realtime add table public.leads;
exception when duplicate_object then null; end $$;
