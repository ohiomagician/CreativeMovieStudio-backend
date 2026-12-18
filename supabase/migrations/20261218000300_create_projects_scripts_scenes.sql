
-- ============================================================
-- Creative Movie Studio
-- Migration 003: Projects, Scripts and Scenes
-- ============================================================

-- 1. MOVIE PROJECTS
-- Each movie project belongs to one authenticated user.

create table if not exists public.projects (
    id uuid primary key default gen_random_uuid(),

    user_id uuid not null
        references auth.users(id) on delete cascade,

    title text not null
        check (char_length(trim(title)) between 1 and 150),

    description text,

    status text not null default 'draft'
        check (status in (
            'draft',
            'storyboarding',
            'ready',
            'generating',
            'completed',
            'archived'
        )),

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    unique (id, user_id)
);

create index if not exists idx_projects_user_id
    on public.projects(user_id);

create index if not exists idx_projects_status
    on public.projects(user_id, status);


-- 2. PROJECT SCRIPTS
-- Supports multiple script versions per movie project.

create table if not exists public.project_scripts (
    id uuid primary key default gen_random_uuid(),

    project_id uuid not null,
    user_id uuid not null,

    version_number integer not null default 1
        check (version_number > 0),

    title text,
    script_text text not null default '',

    status text not null default 'draft'
        check (status in (
            'draft',
            'approved',
            'superseded'
        )),

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint fk_project_scripts_project
        foreign key (project_id, user_id)
        references public.projects(id, user_id)
        on delete cascade,

    unique (id, project_id, user_id),
    unique (project_id, version_number)
);

create index if not exists idx_project_scripts_project
    on public.project_scripts(project_id, user_id);


-- 3. SCENES
-- Each scene belongs to a project and can optionally
-- reference a specific version of its script.

create table if not exists public.scenes (
    id uuid primary key default gen_random_uuid(),

    project_id uuid not null,
    user_id uuid not null,
    script_id uuid,

    scene_number integer not null
        check (scene_number > 0),

    title text not null default 'Untitled Scene',

    description text,
    dialogue text,
    visual_prompt text,

    estimated_duration_seconds integer
        check (
            estimated_duration_seconds is null
            or estimated_duration_seconds between 1 and 3600
        ),

    status text not null default 'draft'
        check (status in (
            'draft',
            'ready',
            'generating',
            'generated',
            'failed'
        )),

    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),

    constraint fk_scenes_project
        foreign key (project_id, user_id)
        references public.projects(id, user_id)
        on delete cascade,

    constraint fk_scenes_script
        foreign key (script_id, project_id, user_id)
        references public.project_scripts(id, project_id, user_id)
        on delete cascade,

    unique (id, project_id, user_id)
);

-- Prevent duplicate scene numbers within a script version.
create unique index if not exists idx_scenes_script_number
    on public.scenes(script_id, scene_number)
    where script_id is not null;

-- Prevent duplicate scene numbers for scenes without a script.
create unique index if not exists idx_scenes_project_number
    on public.scenes(project_id, scene_number)
    where script_id is null;

create index if not exists idx_scenes_project
    on public.scenes(project_id, user_id);

create index if not exists idx_scenes_script
    on public.scenes(script_id);


-- 4. SCENE CHARACTERS
-- Associates existing characters with individual scenes.
-- Composite foreign keys ensure ownership is consistent.

create table if not exists public.scene_characters (
    id uuid primary key default gen_random_uuid(),

    scene_id uuid not null,
    project_id uuid not null,
    character_id uuid not null,
    user_id uuid not null,

    role_name text,

    created_at timestamptz not null default now(),

    constraint fk_scene_characters_scene
        foreign key (scene_id, project_id, user_id)
        references public.scenes(id, project_id, user_id)
        on delete cascade,

    constraint fk_scene_characters_character
        foreign key (character_id, user_id)
        references public.characters(id, user_id)
        on delete cascade,

    unique (scene_id, character_id)
);

create index if not exists idx_scene_characters_scene
    on public.scene_characters(scene_id);

create index if not exists idx_scene_characters_character
    on public.scene_characters(character_id, user_id);


-- 5. UPDATED_AT TRIGGERS

drop trigger if exists projects_updated_at
on public.projects;

create trigger projects_updated_at
before update on public.projects
for each row
execute function public.set_updated_at();


drop trigger if exists project_scripts_updated_at
on public.project_scripts;

create trigger project_scripts_updated_at
before update on public.project_scripts
for each row
execute function public.set_updated_at();


drop trigger if exists scenes_updated_at
on public.scenes;

create trigger scenes_updated_at
before update on public.scenes
for each row
execute function public.set_updated_at();


-- 6. ENABLE ROW LEVEL SECURITY

alter table public.projects enable row level security;
alter table public.project_scripts enable row level security;
alter table public.scenes enable row level security;
alter table public.scene_characters enable row level security;


-- 7. PROJECT SECURITY POLICIES

drop policy if exists "Users can view their own projects"
on public.projects;

create policy "Users can view their own projects"
on public.projects
for select to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can create their own projects"
on public.projects;

create policy "Users can create their own projects"
on public.projects
for insert to authenticated
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can update their own projects"
on public.projects;

create policy "Users can update their own projects"
on public.projects
for update to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can delete their own projects"
on public.projects;

create policy "Users can delete their own projects"
on public.projects
for delete to authenticated
using ((select auth.uid()) = user_id);


-- 8. SCRIPT SECURITY POLICIES

drop policy if exists "Users can view their own scripts"
on public.project_scripts;

create policy "Users can view their own scripts"
on public.project_scripts
for select to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can create their own scripts"
on public.project_scripts;

create policy "Users can create their own scripts"
on public.project_scripts
for insert to authenticated
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can update their own scripts"
on public.project_scripts;

create policy "Users can update their own scripts"
on public.project_scripts
for update to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can delete their own scripts"
on public.project_scripts;

create policy "Users can delete their own scripts"
on public.project_scripts
for delete to authenticated
using ((select auth.uid()) = user_id);


-- 9. SCENE SECURITY POLICIES

drop policy if exists "Users can view their own scenes"
on public.scenes;

create policy "Users can view their own scenes"
on public.scenes
for select to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can create their own scenes"
on public.scenes;

create policy "Users can create their own scenes"
on public.scenes
for insert to authenticated
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can update their own scenes"
on public.scenes;

create policy "Users can update their own scenes"
on public.scenes
for update to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can delete their own scenes"
on public.scenes;

create policy "Users can delete their own scenes"
on public.scenes
for delete to authenticated
using ((select auth.uid()) = user_id);


-- 10. SCENE CHARACTER SECURITY POLICIES

drop policy if exists "Users can view their own scene characters"
on public.scene_characters;

create policy "Users can view their own scene characters"
on public.scene_characters
for select to authenticated
using ((select auth.uid()) = user_id);


drop policy if exists "Users can add their own scene characters"
on public.scene_characters;

create policy "Users can add their own scene characters"
on public.scene_characters
for insert to authenticated
with check ((select auth.uid()) = user_id);


drop policy if exists "Users can remove their own scene characters"
on public.scene_characters;

create policy "Users can remove their own scene characters"
on public.scene_characters
for delete to authenticated
using ((select auth.uid()) = user_id);


-- 11. TABLE PERMISSIONS

revoke all on public.projects,
    public.project_scripts,
    public.scenes,
    public.scene_characters
from anon, authenticated;

grant select, insert, update, delete
on public.projects,
   public.project_scripts,
   public.scenes
to authenticated;

grant select, insert, delete
on public.scene_characters
to authenticated;

-- ============================================================
-- END OF MIGRATION 003
-- ============================================================
