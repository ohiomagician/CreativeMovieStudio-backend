
-- ============================================================
-- Creative Movie Studio
-- Migration 002: Character Management
-- ============================================================

-- 1. CHARACTERS TABLE
-- Each character belongs to one authenticated user.

create table if not exists public.characters (
    id uuid primary key default gen_random_uuid(),

    user_id uuid not null
        references auth.users(id) on delete cascade,

    name text not null
        check (char_length(trim(name)) between 1 and 100),

    description text,

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    unique (id, user_id)
);

create index if not exists idx_characters_user_id
    on public.characters(user_id);


-- 2. CHARACTER ASSETS TABLE
-- One character can have multiple reference photographs.

create table if not exists public.character_assets (
    id uuid primary key default gen_random_uuid(),

    character_id uuid not null,
    user_id uuid not null
        references auth.users(id) on delete cascade,

    storage_path text not null unique,

    original_filename text,
    content_type text not null
        check (content_type in (
            'image/jpeg',
            'image/png',
            'image/webp',
            'image/heic'
        )),

    file_size_bytes bigint
        check (
            file_size_bytes is null
            or file_size_bytes between 1 and 10485760
        ),

    asset_type text not null default 'reference_photo'
        check (asset_type in (
            'reference_photo',
            'thumbnail'
        )),

    created_at timestamptz not null default now(),

    constraint fk_character_assets_character
        foreign key (character_id, user_id)
        references public.characters(id, user_id)
        on delete cascade
);

create index if not exists idx_character_assets_character_id
    on public.character_assets(character_id);

create index if not exists idx_character_assets_user_id
    on public.character_assets(user_id);


-- 3. UPDATED_AT TRIGGER FOR CHARACTERS

drop trigger if exists characters_updated_at
on public.characters;

create trigger characters_updated_at
before update on public.characters
for each row
execute function public.set_updated_at();


-- 4. ENABLE ROW LEVEL SECURITY

alter table public.characters enable row level security;
alter table public.character_assets enable row level security;


-- 5. CHARACTER SECURITY POLICIES

drop policy if exists "Users can view their own characters"
on public.characters;

create policy "Users can view their own characters"
on public.characters
for select
to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can create their own characters"
on public.characters;

create policy "Users can create their own characters"
on public.characters
for insert
to authenticated
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can update their own characters"
on public.characters;

create policy "Users can update their own characters"
on public.characters
for update
to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can delete their own characters"
on public.characters;

create policy "Users can delete their own characters"
on public.characters
for delete
to authenticated
using ((select auth.uid()) = user_id);


-- 6. CHARACTER ASSET SECURITY POLICIES

drop policy if exists "Users can view their own character assets"
on public.character_assets;

create policy "Users can view their own character assets"
on public.character_assets
for select
to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can add their own character assets"
on public.character_assets;

create policy "Users can add their own character assets"
on public.character_assets
for insert
to authenticated
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can update their own character assets"
on public.character_assets;

create policy "Users can update their own character assets"
on public.character_assets
for update
to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can delete their own character assets"
on public.character_assets;

create policy "Users can delete their own character assets"
on public.character_assets
for delete
to authenticated
using ((select auth.uid()) = user_id);


-- 7. TABLE PERMISSIONS

revoke all on public.characters
from anon, authenticated;

revoke all on public.character_assets
from anon, authenticated;

grant select, insert, update, delete
on public.characters
to authenticated;

grant select, insert, update, delete
on public.character_assets
to authenticated;


-- 8. CREATE PRIVATE SUPABASE STORAGE BUCKET

insert into storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
values (
    'character-photos',
    'character-photos',
    false,
    10485760,
    array[
        'image/jpeg',
        'image/png',
        'image/webp',
        'image/heic'
    ]
)
on conflict (id) do nothing;


-- 9. STORAGE SECURITY POLICIES
-- Expected file path:
-- user_id/character_id/unique-filename.jpg

drop policy if exists "Users can view their own character photos"
on storage.objects;

create policy "Users can view their own character photos"
on storage.objects
for select
to authenticated
using (
    bucket_id = 'character-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and exists (
        select 1
        from public.characters c
        where c.id::text = (storage.foldername(name))[2]
          and c.user_id = (select auth.uid())
    )
);


drop policy if exists "Users can upload their own character photos"
on storage.objects;

create policy "Users can upload their own character photos"
on storage.objects
for insert
to authenticated
with check (
    bucket_id = 'character-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and exists (
        select 1
        from public.characters c
        where c.id::text = (storage.foldername(name))[2]
          and c.user_id = (select auth.uid())
    )
);


drop policy if exists "Users can delete their own character photos"
on storage.objects;

create policy "Users can delete their own character photos"
on storage.objects
for delete
to authenticated
using (
    bucket_id = 'character-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and exists (
        select 1
        from public.characters c
        where c.id::text = (storage.foldername(name))[2]
          and c.user_id = (select auth.uid())
    )
);

-- ============================================================
-- END OF MIGRATION 002
-- ============================================================

