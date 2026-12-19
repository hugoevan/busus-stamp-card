-- Warung Bu Sus loyalty card
-- Rules: 1 stamp per order, max 10. 5 stamps = free drink (once per card).
-- 10 stamps = free noodles + snack, then the card restarts at 0.
-- Customers never write to tables directly. Everything goes through the
-- functions below; stamping and redeeming need the staff PIN.

create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;
revoke all on schema private from public;

create table public.cards (
  id             uuid primary key default gen_random_uuid(),
  short_code     text unique not null default upper(substr(md5(random()::text), 1, 6)),
  name           text not null check (length(trim(name)) between 1 and 60),
  phone          text unique check (phone ~ '^[0-9+]{8,16}$'),
  stamps         int  not null default 0 check (stamps between 0 and 10),
  drink_redeemed boolean not null default false,
  cards_completed int not null default 0,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table public.card_events (
  id         bigint generated always as identity primary key,
  card_id    uuid not null references public.cards(id) on delete cascade,
  kind       text not null check (kind in ('stamp','redeem_drink','redeem_meal')),
  stamps_after int not null,
  created_at timestamptz not null default now()
);
create index on public.card_events (card_id, created_at desc);

-- Staff PIN, stored hashed. One row.
create table private.settings (
  id       boolean primary key default true check (id),
  pin_hash text not null
);

-- Failed PIN attempts, for lockout.
create table private.pin_failures (
  at timestamptz not null default now()
);

alter table public.cards enable row level security;
alter table public.card_events enable row level security;
-- No policies: anon/authenticated cannot read or write tables directly.

-- Change the staff PIN (run in the SQL editor as the owner).
create or replace function private.set_staff_pin(new_pin text) returns void
language sql security definer set search_path = '' as $$
  insert into private.settings (pin_hash)
  values (extensions.crypt(new_pin, extensions.gen_salt('bf')))
  on conflict (id) do update set pin_hash = excluded.pin_hash;
$$;

-- Returns null if the PIN is right, else an error message.
-- It returns instead of raising so the failure row is kept (a raise would roll it back).
create or replace function private.check_pin(pin text) returns text
language plpgsql security definer set search_path = '' as $$
declare ok boolean;
begin
  if (select count(*) from private.pin_failures where at > now() - interval '15 minutes') >= 10 then
    return 'Too many wrong PINs. Try again in 15 minutes.';
  end if;
  select s.pin_hash = extensions.crypt(pin, s.pin_hash) into ok from private.settings s;
  if ok is not true then
    insert into private.pin_failures default values;
    return 'Wrong staff PIN.';
  end if;
  return null;
end $$;

-- Shape returned to the page.
create or replace function private.card_json(c public.cards) returns json
language sql immutable as $$
  select json_build_object(
    'id', c.id, 'short_code', c.short_code, 'name', c.name,
    'stamps', c.stamps, 'drink_redeemed', c.drink_redeemed,
    'cards_completed', c.cards_completed,
    'drink_ready', c.stamps >= 5 and not c.drink_redeemed,
    'meal_ready',  c.stamps >= 10);
$$;

-- Customer: make a card. Returns the card. The id is the customer's key; keep it secret.
create or replace function public.create_card(p_name text, p_phone text default null) returns json
language plpgsql security definer set search_path = '' as $$
declare c public.cards;
begin
  insert into public.cards (name, phone)
  values (trim(p_name), nullif(regexp_replace(coalesce(p_phone,''), '[^0-9+]', '', 'g'), ''))
  returning * into c;
  return private.card_json(c);
exception when unique_violation then
  raise exception 'This phone number already has a card. Ask staff to find it.' using errcode = 'P0001';
end $$;

-- Customer: read own card by its secret id.
create or replace function public.get_card(p_card_id uuid) returns json
language sql stable security definer set search_path = '' as $$
  select private.card_json(c) from public.cards c where c.id = p_card_id;
$$;

-- Staff: find a card by short code or phone (lost phone, new device).
create or replace function public.staff_find_card(p_query text, p_pin text) returns json
language plpgsql security definer set search_path = '' as $$
declare err text; c public.cards; q text := upper(trim(p_query));
begin
  err := private.check_pin(p_pin);
  if err is not null then return json_build_object('error', err); end if;
  select * into c from public.cards
   where short_code = q or phone = regexp_replace(q, '[^0-9+]', '', 'g') limit 1;
  if c.id is null then raise exception 'No card found.' using errcode = 'P0001'; end if;
  return private.card_json(c);
end $$;

-- Staff: add one stamp.
create or replace function public.staff_add_stamp(p_card_id uuid, p_pin text) returns json
language plpgsql security definer set search_path = '' as $$
declare err text; c public.cards;
begin
  err := private.check_pin(p_pin);
  if err is not null then return json_build_object('error', err); end if;
  select * into c from public.cards where id = p_card_id for update;
  if c.id is null then raise exception 'Card not found.' using errcode = 'P0001'; end if;
  if c.stamps >= 10 then
    raise exception 'Card is full. Give the free noodles + snack first.' using errcode = 'P0001';
  end if;
  update public.cards set stamps = stamps + 1, updated_at = now() where id = c.id returning * into c;
  insert into public.card_events (card_id, kind, stamps_after) values (c.id, 'stamp', c.stamps);
  return private.card_json(c);
end $$;

-- Staff: give a reward. p_reward = 'drink' or 'meal'.
create or replace function public.staff_redeem(p_card_id uuid, p_reward text, p_pin text) returns json
language plpgsql security definer set search_path = '' as $$
declare err text; c public.cards;
begin
  err := private.check_pin(p_pin);
  if err is not null then return json_build_object('error', err); end if;
  select * into c from public.cards where id = p_card_id for update;
  if c.id is null then raise exception 'Card not found.' using errcode = 'P0001'; end if;

  if p_reward = 'drink' then
    if c.stamps < 5 then raise exception 'Needs 5 stamps for a free drink.' using errcode = 'P0001'; end if;
    if c.drink_redeemed then raise exception 'Free drink already given on this card.' using errcode = 'P0001'; end if;
    update public.cards set drink_redeemed = true, updated_at = now() where id = c.id returning * into c;
    insert into public.card_events (card_id, kind, stamps_after) values (c.id, 'redeem_drink', c.stamps);
  elsif p_reward = 'meal' then
    if c.stamps < 10 then raise exception 'Needs 10 stamps for free noodles + snack.' using errcode = 'P0001'; end if;
    update public.cards
       set stamps = 0, drink_redeemed = false, cards_completed = cards_completed + 1, updated_at = now()
     where id = c.id returning * into c;
    insert into public.card_events (card_id, kind, stamps_after) values (c.id, 'redeem_meal', 0);
  else
    raise exception 'Unknown reward.' using errcode = 'P0001';
  end if;
  return private.card_json(c);
end $$;

-- Lock down: only the public functions are callable by the page.
revoke all on all functions in schema private from public, anon, authenticated;
revoke all on function public.create_card(text,text), public.get_card(uuid),
  public.staff_find_card(text,text), public.staff_add_stamp(uuid,text),
  public.staff_redeem(uuid,text,text) from public;
grant execute on function public.create_card(text,text), public.get_card(uuid),
  public.staff_find_card(text,text), public.staff_add_stamp(uuid,text),
  public.staff_redeem(uuid,text,text) to anon, authenticated;
