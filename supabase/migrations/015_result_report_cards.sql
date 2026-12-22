-- Individual report cards for published student results.
-- This migration is additive and does not change 014_result_publication.

create table if not exists public.result_report_cards (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  enrollment_id uuid not null references public.student_enrollments(id) on delete cascade,
  student_id uuid not null references public.students(id) on delete cascade,
  academic_year_id uuid not null references public.academic_years(id) on delete cascade,
  class_id uuid not null references public.classes(id) on delete cascade,
  round app.exam_round not null,
  attachment_id uuid not null references public.attachments(id) on delete restrict,
  match_status text not null default 'matched'
    check (match_status in ('matched', 'manual_review')),
  source_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  constraint result_report_cards_scope_uq
    unique (student_id, academic_year_id, round)
);

create index if not exists result_report_cards_scope_idx
  on public.result_report_cards (
    school_id, academic_year_id, class_id, round, match_status
  );

alter table public.result_report_cards enable row level security;

drop policy if exists rls_insert_report_card_attachments on public.attachments;
create policy rls_insert_report_card_attachments
  on public.attachments for insert to authenticated
  with check (
    school_id = app.current_school_id()
    and uploaded_by = auth.uid()
    and entity_type in ('student', 'students')
    and coalesce(metadata->>'report_card', 'false') = 'true'
    and exists (
      select 1
      from public.students s
      where s.id::text = entity_id
        and s.school_id = app.current_school_id()
    )
    and app.has_perm('results.publish')
  );

grant insert on public.attachments to authenticated;

create or replace function public.list_result_report_cards(
  p_academic_year_id uuid,
  p_class_id uuid,
  p_round app.exam_round
)
returns table (
  student_id uuid,
  attachment_id uuid,
  match_status text,
  original_name text,
  bucket text,
  storage_path text,
  source_name text,
  updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = pg_catalog, public, app, pg_temp
as $$
declare
  v_school_id uuid := app.current_school_id();
begin
  perform app.require_perm('results.publish');
  return query
  select
    r.student_id,
    r.attachment_id,
    r.match_status,
    a.original_name,
    a.bucket,
    a.storage_path,
    r.source_name,
    r.updated_at
  from public.result_report_cards r
  join public.attachments a on a.id = r.attachment_id
  where r.school_id = v_school_id
    and r.academic_year_id = p_academic_year_id
    and r.class_id = p_class_id
    and r.round = p_round
    and not a.is_deleted;
end;
$$;

create or replace function public.upsert_result_report_card(
  p_academic_year_id uuid,
  p_class_id uuid,
  p_round app.exam_round,
  p_student_id uuid,
  p_attachment_id uuid,
  p_match_status text default 'matched',
  p_source_name text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, app, pg_temp
as $$
declare
  v_school_id uuid := app.current_school_id();
  v_enrollment public.student_enrollments;
  v_attachment public.attachments;
  v_id uuid;
begin
  perform app.require_perm('results.publish');
  if p_match_status not in ('matched', 'manual_review') then
    raise exception 'حالة مطابقة الصحيفة غير صالحة.';
  end if;

  select * into v_enrollment
  from public.student_enrollments
  where student_id = p_student_id
    and academic_year_id = p_academic_year_id
    and class_id = p_class_id
  limit 1;
  if v_enrollment.id is null then
    raise exception 'الطالب المحدد غير مسجل في الصف والفصل والسنة المحددة.';
  end if;

  select * into v_attachment
  from public.attachments
  where id = p_attachment_id
    and school_id = v_school_id
    and entity_type in ('student', 'students')
    and entity_id = p_student_id::text
    and not is_deleted;
  if v_attachment.id is null then
    raise exception 'المرفق غير صالح أو لا ينتمي إلى الطالب المحدد.';
  end if;

  insert into public.result_report_cards (
    school_id, enrollment_id, student_id, academic_year_id, class_id, round,
    attachment_id, match_status, source_name, created_by, updated_by
  ) values (
    v_school_id, v_enrollment.id, p_student_id, p_academic_year_id,
    p_class_id, p_round, p_attachment_id, p_match_status, p_source_name,
    auth.uid(), auth.uid()
  )
  on conflict (student_id, academic_year_id, round) do update
  set class_id = excluded.class_id,
      enrollment_id = excluded.enrollment_id,
      attachment_id = excluded.attachment_id,
      match_status = excluded.match_status,
      source_name = excluded.source_name,
      updated_at = now(),
      updated_by = auth.uid()
  returning id into v_id;

  return jsonb_build_object('id', v_id, 'match_status', p_match_status);
end;
$$;

create or replace function public.student_portal_report_cards()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, app, pg_temp
as $$
declare
  v_student_id uuid := app.current_student_portal_id();
begin
  if v_student_id is null then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'academic_year_id', r.academic_year_id,
      'round', r.round::text,
      'attachment_id', r.attachment_id,
      'bucket', a.bucket,
      'storage_path', a.storage_path,
      'original_name', a.original_name,
      'mime_type', a.mime_type,
      'published_at', rp.published_at
    ) order by y.start_date desc, r.round)
    from public.result_report_cards r
    join public.attachments a on a.id = r.attachment_id
    join public.result_publications rp
      on rp.enrollment_id = r.enrollment_id
     and rp.academic_year_id = r.academic_year_id
     and rp.round = r.round
    join public.academic_years y on y.id = r.academic_year_id
    join public.term_results tr
      on tr.enrollment_id = r.enrollment_id
     and tr.academic_year_id = r.academic_year_id
     and tr.round = r.round
    where r.student_id = v_student_id
      and not r.match_status = 'manual_review'
      and not a.is_deleted
      and rp.is_published
      and tr.status in ('approved', 'closed')
      and tr.decision <> 'incomplete'
  ), '[]'::jsonb);
end;
$$;

drop policy if exists result_report_cards_authorized_admin on public.result_report_cards;
create policy result_report_cards_authorized_admin
  on public.result_report_cards for all to authenticated
  using (school_id = app.current_school_id() and app.has_perm('results.publish'))
  with check (school_id = app.current_school_id() and app.has_perm('results.publish'));

revoke all on public.result_report_cards from public, anon, authenticated;
grant select on public.result_report_cards to authenticated;

revoke all on function public.list_result_report_cards(uuid, uuid, app.exam_round)
  from public, anon, authenticated;
grant execute on function public.list_result_report_cards(uuid, uuid, app.exam_round)
  to authenticated;

revoke all on function public.upsert_result_report_card(uuid, uuid, app.exam_round, uuid, uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.upsert_result_report_card(uuid, uuid, app.exam_round, uuid, uuid, text, text)
  to authenticated;

revoke all on function public.student_portal_report_cards()
  from public, anon, authenticated;
grant execute on function public.student_portal_report_cards()
  to authenticated;

drop policy if exists "published student report card access"
  on storage.objects;
create policy "published student report card access"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'attachments'
    and (
      (
        app.is_active_user()
        and app.has_perm('results.publish')
        and exists (
          select 1
          from public.attachments a
          where a.bucket = 'attachments'
            and a.storage_path = storage.objects.name
            and a.school_id = app.current_school_id()
        )
      )
      or (
        exists (
          select 1
          from public.result_report_cards r
          join public.attachments a on a.id = r.attachment_id
          join public.result_publications rp
            on rp.enrollment_id = r.enrollment_id
           and rp.academic_year_id = r.academic_year_id
           and rp.round = r.round
          join public.term_results tr
            on tr.enrollment_id = r.enrollment_id
           and tr.academic_year_id = r.academic_year_id
           and tr.round = r.round
          where r.student_id = app.current_student_portal_id()
            and r.match_status = 'matched'
            and a.storage_path = storage.objects.name
            and not a.is_deleted
            and rp.is_published
            and tr.status in ('approved', 'closed')
            and tr.decision <> 'incomplete'
        )
      )
    )
  );

drop policy if exists "result publishers upload report cards"
  on storage.objects;
create policy "result publishers upload report cards"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'attachments'
    and name like 'student/%'
    and app.is_active_user()
    and app.has_perm('results.publish')
    and exists (
      select 1
      from public.students s
      where s.id::text = split_part(storage.objects.name, '/', 2)
        and s.school_id = app.current_school_id()
    )
  );

drop policy if exists "result publishers delete report cards"
  on storage.objects;
create policy "result publishers delete report cards"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'attachments'
    and name like 'student/%'
    and app.is_active_user()
    and app.has_perm('results.publish')
    and exists (
      select 1
      from public.attachments a
      where a.bucket = 'attachments'
        and a.storage_path = storage.objects.name
        and a.school_id = app.current_school_id()
        and a.entity_type in ('student', 'students')
    )
  );

notify pgrst, 'reload schema';
