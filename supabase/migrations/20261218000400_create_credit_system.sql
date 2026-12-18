
-- ============================================================
-- Creative Movie Studio
-- Migration 004: Shared Credit System
-- ============================================================

-- 1. CREDIT WALLETS
-- One wallet per user, shared by mobile and desktop.

create table if not exists public.credit_wallets (
    id uuid primary key default gen_random_uuid(),

    user_id uuid not null unique
        references auth.users(id) on delete cascade,

    available_credits bigint not null default 0
        check (available_credits >= 0),

    reserved_credits bigint not null default 0
        check (reserved_credits >= 0),

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);


-- 2. CREDIT RESERVATIONS
-- Tracks credits temporarily reserved for generation jobs.

create table if not exists public.credit_reservations (
    id uuid primary key default gen_random_uuid(),

    user_id uuid not null
        references auth.users(id) on delete cascade,

    amount bigint not null
        check (amount > 0),

    idempotency_key text not null
        check (char_length(trim(idempotency_key)) between 1 and 200),

    description text,

    status text not null default 'reserved'
        check (status in (
            'reserved',
            'committed',
            'released'
        )),

    created_at timestamptz not null default now(),
    completed_at timestamptz,

    unique (user_id, idempotency_key),
    unique (id, user_id)
);

create index if not exists idx_credit_reservations_user
    on public.credit_reservations(user_id, created_at desc);


-- 3. CREDIT TRANSACTIONS
-- Permanent ledger recording every balance movement.

create table if not exists public.credit_transactions (
    id uuid primary key default gen_random_uuid(),

    user_id uuid not null
        references auth.users(id) on delete cascade,

    reservation_id uuid,

    transaction_type text not null
        check (transaction_type in (
            'reservation',
            'commit',
            'release',
            'purchase',
            'subscription_grant',
            'refund',
            'admin_adjustment'
        )),

    available_delta bigint not null default 0,
    reserved_delta bigint not null default 0,

    idempotency_key text not null
        check (char_length(trim(idempotency_key)) between 1 and 200),

    description text,
    metadata jsonb not null default '{}'::jsonb,

    created_at timestamptz not null default now(),

    constraint fk_credit_transaction_reservation
        foreign key (reservation_id, user_id)
        references public.credit_reservations(id, user_id),

    unique (user_id, idempotency_key)
);

create index if not exists idx_credit_transactions_user
    on public.credit_transactions(user_id, created_at desc);

create index if not exists idx_credit_transactions_reservation
    on public.credit_transactions(reservation_id);


-- 4. CREATE A WALLET AUTOMATICALLY FOR NEW USERS

create or replace function public.handle_new_credit_wallet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.credit_wallets (user_id)
    values (new.id)
    on conflict (user_id) do nothing;

    return new;
end;
$$;

drop trigger if exists on_auth_user_create_credit_wallet
on auth.users;

create trigger on_auth_user_create_credit_wallet
after insert on auth.users
for each row
execute function public.handle_new_credit_wallet();


-- Create wallets for existing accounts as well.
insert into public.credit_wallets (user_id)
select id
from auth.users
on conflict (user_id) do nothing;


-- 5. WALLET UPDATED_AT TRIGGER

drop trigger if exists credit_wallets_updated_at
on public.credit_wallets;

create trigger credit_wallets_updated_at
before update on public.credit_wallets
for each row
execute function public.set_updated_at();


-- 6. ENABLE ROW LEVEL SECURITY

alter table public.credit_wallets enable row level security;
alter table public.credit_reservations enable row level security;
alter table public.credit_transactions enable row level security;


-- 7. USERS CAN ONLY READ THEIR OWN CREDIT INFORMATION

drop policy if exists "Users can view their own credit wallet"
on public.credit_wallets;

create policy "Users can view their own credit wallet"
on public.credit_wallets
for select
to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can view their own credit reservations"
on public.credit_reservations;

create policy "Users can view their own credit reservations"
on public.credit_reservations
for select
to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can view their own credit transactions"
on public.credit_transactions;

create policy "Users can view their own credit transactions"
on public.credit_transactions
for select
to authenticated
using ((select auth.uid()) = user_id);


-- 8. TABLE PERMISSIONS
-- Clients cannot directly modify wallet balances or ledger records.

revoke all on public.credit_wallets,
    public.credit_reservations,
    public.credit_transactions
from anon, authenticated;

grant select on public.credit_wallets,
    public.credit_reservations,
    public.credit_transactions
to authenticated;



-- 9. RESERVE CREDITS
-- Server-only function. Called by a trusted backend function.

create or replace function public.reserve_credits(
    p_user_id uuid,
    p_amount bigint,
    p_idempotency_key text,
    p_description text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_wallet public.credit_wallets%rowtype;
    v_reservation_id uuid;
    v_existing_amount bigint;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Server authorization required';
    end if;

    if p_user_id is null or p_amount is null or p_amount <= 0 then
        raise exception 'Invalid user or credit amount';
    end if;

    if p_idempotency_key is null
       or char_length(trim(p_idempotency_key)) = 0
       or char_length(p_idempotency_key) > 200 then
        raise exception 'A valid idempotency key is required';
    end if;

    insert into public.credit_wallets (user_id)
    values (p_user_id)
    on conflict (user_id) do nothing;

    select *
    into v_wallet
    from public.credit_wallets
    where user_id = p_user_id
    for update;

    select id, amount
    into v_reservation_id, v_existing_amount
    from public.credit_reservations
    where user_id = p_user_id
      and idempotency_key = p_idempotency_key;

    if found then
        if v_existing_amount <> p_amount then
            raise exception 'Idempotency key reused with a different amount';
        end if;

        return v_reservation_id;
    end if;

    if v_wallet.available_credits < p_amount then
        raise exception 'Insufficient available credits';
    end if;

    insert into public.credit_reservations (
        user_id, amount, idempotency_key, description
    )
    values (
        p_user_id, p_amount, p_idempotency_key, p_description
    )
    returning id into v_reservation_id;

    update public.credit_wallets
    set available_credits = available_credits - p_amount,
        reserved_credits = reserved_credits + p_amount
    where user_id = p_user_id;

    insert into public.credit_transactions (
        user_id, reservation_id, transaction_type,
        available_delta, reserved_delta,
        idempotency_key, description
    )
    values (
        p_user_id, v_reservation_id, 'reservation',
        -p_amount, p_amount,
        'reserve:' || p_idempotency_key, p_description
    );

    return v_reservation_id;
end;
$$;


-- 10. COMMIT A RESERVATION
-- Only the trusted backend can confirm successful generation.

create or replace function public.commit_credit_reservation(
    p_user_id uuid,
    p_reservation_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_reservation public.credit_reservations%rowtype;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Server authorization required';
    end if;

    select *
    into v_reservation
    from public.credit_reservations
    where id = p_reservation_id
      and user_id = p_user_id
    for update;

    if not found then
        raise exception 'Reservation not found';
    end if;

    if v_reservation.status = 'committed' then
        return true;
    end if;

    if v_reservation.status <> 'reserved' then
        raise exception 'Reservation is not active';
    end if;

    update public.credit_wallets
    set reserved_credits = reserved_credits - v_reservation.amount
    where user_id = p_user_id
      and reserved_credits >= v_reservation.amount;

    if not found then
        raise exception 'Reserved credit balance is inconsistent';
    end if;

    update public.credit_reservations
    set status = 'committed', completed_at = now()
    where id = p_reservation_id;

    insert into public.credit_transactions (
        user_id, reservation_id, transaction_type,
        available_delta, reserved_delta,
        idempotency_key, description
    )
    values (
        p_user_id, p_reservation_id, 'commit',
        0, -v_reservation.amount,
        'commit:' || p_reservation_id::text,
        'Generation completed'
    );

    return true;
end;
$$;


-- 11. RELEASE A RESERVATION
-- Only the trusted backend can release credits after failure.

create or replace function public.release_credit_reservation(
    p_user_id uuid,
    p_reservation_id uuid,
    p_description text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_reservation public.credit_reservations%rowtype;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Server authorization required';
    end if;

    select *
    into v_reservation
    from public.credit_reservations
    where id = p_reservation_id
      and user_id = p_user_id
    for update;

    if not found then
        raise exception 'Reservation not found';
    end if;

    if v_reservation.status = 'released' then
        return true;
    end if;

    if v_reservation.status <> 'reserved' then
        raise exception 'Reservation is not active';
    end if;

    update public.credit_wallets
    set available_credits = available_credits + v_reservation.amount,
        reserved_credits = reserved_credits - v_reservation.amount
    where user_id = p_user_id
      and reserved_credits >= v_reservation.amount;

    if not found then
        raise exception 'Reserved credit balance is inconsistent';
    end if;

    update public.credit_reservations
    set status = 'released', completed_at = now()
    where id = p_reservation_id;

    insert into public.credit_transactions (
        user_id, reservation_id, transaction_type,
        available_delta, reserved_delta,
        idempotency_key, description
    )
    values (
        p_user_id, p_reservation_id, 'release',
        v_reservation.amount, -v_reservation.amount,
        'release:' || p_reservation_id::text,
        coalesce(p_description, 'Generation failed or cancelled')
    );

    return true;
end;
$$;


-- 12. RESTRICT EXECUTION TO THE SERVER ROLE

revoke all on function public.reserve_credits(uuid, bigint, text, text)
from public, anon, authenticated;

revoke all on function public.commit_credit_reservation(uuid, uuid)
from public, anon, authenticated;

revoke all on function public.release_credit_reservation(uuid, uuid, text)
from public, anon, authenticated;

grant execute on function public.reserve_credits(uuid, bigint, text, text)
to service_role;

grant execute on function public.commit_credit_reservation(uuid, uuid)
to service_role;

grant execute on function public.release_credit_reservation(uuid, uuid, text)
to service_role;


-- ============================================================
-- END OF MIGRATION 004
-- ============================================================
