-- Customer login (phone + card code) and staff dashboard helpers.
-- Safe to run on top of 0001: it only adds and replaces functions.

-- Failed customer logins, for lockout per phone.
create table if not exists private.login_failures (
  phone text not null,
  at    timestamptz not null default now()
);
alter table private.login_failures enable row level security;

-- Customer: open an existing card with phone number + card code.
-- 5 wrong codes for one phone in 15 minutes locks that phone for 15 minutes.
create or replace function public.customer_login(p_phone text, p_code text) returns json
language plpgsql security definer set search_path = '' as $$
declare c public.cards; ph text := regexp_replace(coalesce(p_phone,''), '[^0-9+]', '', 'g');
begin
  if (select count(*) from private.login_failures
       where phone = ph and at > now() - interval '15 minutes') >= 5 then
    return json_build_object('error', 'Too many tries. Wait 15 minutes, or ask staff to open your card.');
  end if;
  select * into c from public.cards where phone = ph and short_code = upper(trim(p_code));
  if c.id is null then
    insert into private.login_failures (phone) values (ph);
    return json_build_object('error', 'Phone number and card code don''t match. The code is on your card, like ADAF51.');
  end if;
  return private.card_json(c);
end $$;

-- Staff: check the PIN once when logging in to the dashboard.
create or replace function public.staff_login(p_pin text) returns json
language plpgsql security definer set search_path = '' as $$
declare err text;
begin
  err := private.check_pin(p_pin);
  if err is not null then return json_build_object('error', err); end if;
  return json_build_object('ok', true);
end $$;

-- Staff: find a card by QR (card id), card code or phone.
create or replace function public.staff_find_card(p_query text, p_pin text) returns json
language plpgsql security definer set search_path = '' as $$
declare err text; c public.cards; q text := trim(coalesce(p_query,''));
begin
  err := private.check_pin(p_pin);
  if err is not null then return json_build_object('error', err); end if;
  if q ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select * into c from public.cards where id = q::uuid;
  else
    select * into c from public.cards
     where short_code = upper(q) or phone = regexp_replace(q, '[^0-9+]', '', 'g') limit 1;
  end if;
  if c.id is null then return json_build_object('error', 'No card found.'); end if;
  return private.card_json(c);
end $$;

revoke all on function public.customer_login(text,text), public.staff_login(text) from public;
grant execute on function public.customer_login(text,text), public.staff_login(text),
  public.staff_find_card(text,text) to anon, authenticated;
