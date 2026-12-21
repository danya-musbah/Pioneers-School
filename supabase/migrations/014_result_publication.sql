-- Explicit, reversible publication state for approved student results.
insert into public.permission_operations(key, label_ar, sort_order)
values ('publish', 'نشر', 170)
on conflict (key) do update
set label_ar = excluded.label_ar, sort_order = excluded.sort_order;

insert into public.permissions(
  key, category, label, label_ar, group_ar, is_sensitive, sort_order,
  section_key, operation_key
) values (
  'results.publish', 'academic', 'Publish student results',
  'إدارة نشر النتائج', 'النتائج', true, 33, 'assessment', 'publish'
)
on conflict (key) do update
set label = excluded.label,
    label_ar = excluded.label_ar,
    group_ar = excluded.group_ar,
    is_sensitive = excluded.is_sensitive,
    sort_order = excluded.sort_order,
    section_key = excluded.section_key,
    operation_key = excluded.operation_key;

create table if not exists public.result_publications (
  id uuid primary key default gen_random_uuid(),
  enrollment_id uuid not null references public.student_enrollments(id) on delete restrict,
  academic_year_id uuid not null references public.academic_years(id) on delete restrict,
  round app.exam_round not null,
  is_published boolean not null default false,
  published_at timestamptz,
  published_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  constraint result_publications_enrollment_round_uq
    unique (enrollment_id, round),
  constraint result_publications_published_state_ck
    check (not is_published or (published_at is not null and published_by is not null))
);

create index if not exists result_publications_year_round_published_idx
  on public.result_publications(academic_year_id, round, is_published);

create or replace function app.result_publication_in_current_school(
  p_enrollment_id uuid,
  p_academic_year_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, app, pg_temp
as $$
  select app.has_perm('results.publish')
    and exists (
      select 1
      from public.student_enrollments e
      join public.classes c on c.id = e.class_id
      join public.academic_years y on y.id = e.academic_year_id
      where e.id = p_enrollment_id
        and e.academic_year_id = p_academic_year_id
        and c.school_id = app.current_school_id()
        and y.school_id = app.current_school_id()
    );
$$;
revoke all on function app.result_publication_in_current_school(uuid, uuid)
  from public, anon, authenticated;
grant execute on function app.result_publication_in_current_school(uuid, uuid)
  to authenticated;

alter table public.result_publications enable row level security;
drop policy if exists result_publications_authorized_read
  on public.result_publications;
create policy result_publications_authorized_read
  on public.result_publications
  for select to authenticated
  using (app.result_publication_in_current_school(
    enrollment_id, academic_year_id
  ));
revoke all on public.result_publications from public, anon, authenticated;
grant select on public.result_publications to authenticated;

create or replace function public.list_result_publication_students(
  p_academic_year_id uuid,
  p_class_id uuid,
  p_round app.exam_round
)
returns table (
  enrollment_id uuid,
  student_id uuid,
  student_number text,
  student_name text,
  class_name text,
  academic_year_name text,
  round text,
  is_publish_eligible boolean,
  result_status text,
  decision text,
  is_published boolean,
  published_at timestamptz,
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
  if p_academic_year_id is null or p_class_id is null or p_round is null then
    raise exception 'السنة الدراسية والفصل وفترة النتائج مطلوبة.';
  end if;
  if not exists (
    select 1
    from public.academic_years y
    join public.classes c on c.academic_year_id = y.id
    where y.id = p_academic_year_id
      and c.id = p_class_id
      and y.school_id = v_school_id
      and c.school_id = v_school_id
      and c.is_active
      and not c.is_archived
  ) then
    raise exception 'الفصل المحدد غير موجود أو لا يتبع المدرسة الحالية.';
  end if;

  return query
  select
    e.id,
    s.id,
    s.student_number,
    s.full_name,
    coalesce(nullif(c.section_name, ''), nullif(c.section_code, ''), c.name_ar),
    coalesce(y.name_ar, y.label, y.code),
    p_round::text,
    (
      e.outcome = 'in_progress'
      and s.educational_status = 'active'
      and not s.is_archived
    ),
    tr.status::text,
    tr.decision::text,
    coalesce(rp.is_published, false),
    rp.published_at,
    rp.updated_at
  from public.student_enrollments e
  join public.students s on s.id = e.student_id
  join public.classes c on c.id = e.class_id
  join public.academic_years y on y.id = e.academic_year_id
  left join public.term_results tr
    on tr.enrollment_id = e.id
   and tr.academic_year_id = e.academic_year_id
   and tr.round = p_round
  left join public.result_publications rp
    on rp.enrollment_id = e.id
   and rp.academic_year_id = e.academic_year_id
   and rp.round = p_round
  where e.academic_year_id = p_academic_year_id
    and e.class_id = p_class_id
    and s.school_id = v_school_id
  order by e.roll_number nulls last, s.full_name, s.student_number;
end;
$$;

create or replace function public.set_result_publication(
  p_academic_year_id uuid,
  p_class_id uuid,
  p_round app.exam_round,
  p_student_ids uuid[] default null,
  p_is_published boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, app, pg_temp
as $$
declare
  v_school_id uuid := app.current_school_id();
  v_actor_id uuid := auth.uid();
  v_actor_label text;
  v_target record;
  v_result_status text;
  v_decision text;
  v_old_is_published boolean;
  v_old_published_at timestamptz;
  v_changed boolean;
  v_target_count integer := 0;
  v_affected_count integer := 0;
begin
  perform app.require_perm('results.publish');
  if p_academic_year_id is null or p_class_id is null or p_round is null
    or p_is_published is null then
    raise exception 'السنة الدراسية والفصل وفترة النتائج والإجراء مطلوبة.';
  end if;
  if not exists (
    select 1
    from public.academic_years y
    join public.classes c on c.academic_year_id = y.id
    where y.id = p_academic_year_id
      and c.id = p_class_id
      and y.school_id = v_school_id
      and c.school_id = v_school_id
      and c.is_active
      and not c.is_archived
  ) then
    raise exception 'الفصل المحدد غير موجود أو لا يتبع المدرسة الحالية.';
  end if;
  if p_student_ids is not null and (
    cardinality(p_student_ids) = 0
    or cardinality(p_student_ids) > 2000
    or array_position(p_student_ids, null) is not null
    or cardinality(p_student_ids) <> (
      select count(distinct student_id)
      from unnest(p_student_ids) as requested(student_id)
    )
  ) then
    raise exception 'قائمة الطلاب المحددة غير صالحة.';
  end if;

  perform pg_advisory_xact_lock(
    hashtext(p_academic_year_id::text),
    hashtext(p_class_id::text || ':' || p_round::text)
  );

  if p_student_ids is not null then
    if p_is_published then
      select count(*) into v_target_count
      from public.student_enrollments e
      join public.students s on s.id = e.student_id
      where e.academic_year_id = p_academic_year_id
        and e.class_id = p_class_id
        and e.outcome = 'in_progress'
        and s.school_id = v_school_id
        and s.educational_status = 'active'
        and not s.is_archived
        and e.student_id = any(p_student_ids);
    else
      select count(*) into v_target_count
      from public.student_enrollments e
      join public.classes c on c.id = e.class_id
      join public.academic_years y on y.id = e.academic_year_id
      where e.academic_year_id = p_academic_year_id
        and e.class_id = p_class_id
        and c.school_id = v_school_id
        and y.school_id = v_school_id
        and e.student_id = any(p_student_ids);
    end if;
    if v_target_count <> cardinality(p_student_ids) then
      raise exception 'يتضمن الاختيار طالبًا خارج الفصل أو غير مسجل فيه حاليًا.';
    end if;
  end if;

  select p.full_name into v_actor_label
  from public.profiles p
  where p.id = v_actor_id
    and p.school_id = v_school_id
    and p.status = 'active';
  if v_actor_label is null then
    raise exception 'تعذر التحقق من حساب الموظف الحالي.';
  end if;

  for v_target in
    select e.id as enrollment_id, e.student_id, s.student_number, s.full_name
    from public.student_enrollments e
    join public.students s on s.id = e.student_id
    join public.classes c on c.id = e.class_id
    join public.academic_years y on y.id = e.academic_year_id
    where e.academic_year_id = p_academic_year_id
      and e.class_id = p_class_id
      and s.school_id = v_school_id
      and c.school_id = v_school_id
      and y.school_id = v_school_id
      and (
        (
          p_is_published
          and e.outcome = 'in_progress'
          and s.educational_status = 'active'
          and not s.is_archived
        )
        or (
          not p_is_published
          and (
            (p_student_ids is not null and e.student_id = any(p_student_ids))
            or (
              p_student_ids is null
              and exists (
                select 1
                from public.result_publications existing
                where existing.enrollment_id = e.id
                  and existing.academic_year_id = p_academic_year_id
                  and existing.round = p_round
                  and existing.is_published
              )
            )
          )
        )
      )
    order by e.id
    for update of e
  loop
    v_target_count := v_target_count + case when p_student_ids is null then 1 else 0 end;

    select rp.is_published, rp.published_at
      into v_old_is_published, v_old_published_at
    from public.result_publications rp
    where rp.enrollment_id = v_target.enrollment_id
      and rp.academic_year_id = p_academic_year_id
      and rp.round = p_round
    for update;
    if not found then
      v_old_is_published := false;
      v_old_published_at := null;
    end if;

    if p_is_published then
      select tr.status::text, tr.decision::text
        into v_result_status, v_decision
      from public.term_results tr
      where tr.enrollment_id = v_target.enrollment_id
        and tr.academic_year_id = p_academic_year_id
        and tr.round = p_round
      for update;
      if not found or v_result_status not in ('approved', 'closed')
        or v_decision = 'incomplete' then
        raise exception 'لا يمكن النشر قبل اعتماد نتيجة مكتملة لكل طالب محدد (%).',
          v_target.student_number;
      end if;

      if not v_old_is_published then
        insert into public.result_publications as current_publication(
          enrollment_id, academic_year_id, round, is_published,
          published_at, published_by, updated_at, updated_by
        ) values (
          v_target.enrollment_id, p_academic_year_id, p_round, true,
          now(), v_actor_id, now(), v_actor_id
        )
        on conflict (enrollment_id, round) do update
          set is_published = true,
              published_at = excluded.published_at,
              published_by = excluded.published_by,
              updated_at = excluded.updated_at,
              updated_by = excluded.updated_by
          where not current_publication.is_published;
        v_changed := found;
      else
        v_changed := false;
      end if;
    else
      update public.result_publications
      set is_published = false,
          updated_at = now(),
          updated_by = v_actor_id
      where enrollment_id = v_target.enrollment_id
        and academic_year_id = p_academic_year_id
        and round = p_round
        and is_published
      returning true into v_changed;
      v_changed := coalesce(v_changed, false);
    end if;

    if v_changed then
      v_affected_count := v_affected_count + 1;
      insert into public.audit_logs(
        user_id, actor_id, actor_label, action, entity_type, entity_id,
        academic_year_id, school_id, old_value, new_value, description,
        metadata
      ) values (
        v_actor_id,
        v_actor_id,
        v_actor_label,
        case when p_is_published
          then 'results.published'
          else 'results.publication_revoked'
        end,
        'result_publication',
        v_target.student_id::text,
        p_academic_year_id,
        v_school_id,
        jsonb_build_object(
          'is_published', coalesce(v_old_is_published, false),
          'published_at', v_old_published_at
        ),
        jsonb_build_object(
          'is_published', p_is_published,
          'published_at', case
            when p_is_published then now()
            else v_old_published_at
          end,
          'round', p_round,
          'class_id', p_class_id,
          'student_number', v_target.student_number
        ),
        case when p_is_published
          then 'نشر نتيجة طالب في بوابة الطلاب'
          else 'سحب نشر نتيجة طالب من بوابة الطلاب'
        end,
        jsonb_build_object(
          'round', p_round,
          'class_id', p_class_id,
          'student_number', v_target.student_number
        )
      );
    end if;
  end loop;

  if v_target_count = 0 and (p_is_published or p_student_ids is not null) then
    raise exception 'لا يوجد طلاب مسجلون حاليًا في الفصل المحدد.';
  end if;

  return jsonb_build_object(
    'affected_count', v_affected_count,
    'requested_count', v_target_count,
    'is_published', p_is_published
  );
end;
$$;

-- This RPC resolves the student only from their Auth identity. It intentionally
-- accepts no student ID and is the separate portal's published-results API.
create or replace function public.student_portal_published_results()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, app, extensions, pg_temp
as $$
declare
  v_student_id uuid := app.current_student_portal_id();
begin
  if v_student_id is null then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'academic_year_id', y.id,
        'academic_year', coalesce(y.name_ar, y.label, y.code),
        'round', tr.round::text,
        'examination_period', case tr.round
          when 'first' then 'الدور الأول'
          when 'second' then 'الدور الثاني'
        end,
        'student_name', s.full_name,
        'student_number', s.student_number,
        'grade_name', g.name_ar,
        'class', coalesce(
          nullif(btrim(c.section_name), ''),
          nullif(btrim(c.section_code), ''),
          nullif(btrim(c.name_ar), '')
        ),
        'published_at', rp.published_at,
        'total_score', tr.total_score,
        'max_total', tr.max_total,
        'average', tr.average,
        'percentage', tr.percentage,
        'grade_label', tr.grade_label,
        'decision', tr.decision::text,
        'subjects', coalesce((
          select jsonb_agg(jsonb_build_object(
            'subject', sub.name_ar,
            'percentage', sr.percentage,
            'grade', coalesce(gb.label_ar, '—'),
            'coursework_score', sr.coursework_score,
            'final_exam_score', sr.final_exam_score,
            'total_score', sr.total_score,
            'max_score', sr.max_score,
            'decision', sr.decision::text
          ) order by sub.sort_order, sub.name_ar)
          from public.subject_results sr
          join public.grade_subjects gs on gs.id = sr.grade_subject_id
          join public.subjects sub on sub.id = gs.subject_id
          left join public.grade_bands gb
            on sr.percentage between gb.min_pct and gb.max_pct
          where sr.enrollment_id = e.id
            and sr.round = tr.round
        ), '[]'::jsonb)
      )
      order by y.start_date desc, tr.round
    )
    from public.result_publications rp
    join public.student_enrollments e on e.id = rp.enrollment_id
    join public.students s on s.id = e.student_id
    join public.academic_years y on y.id = rp.academic_year_id
    left join public.school_grades g
      on g.id = e.grade_id
     and g.school_id = s.school_id
    left join public.classes c
      on c.id = e.class_id
     and c.school_id = s.school_id
     and c.academic_year_id = rp.academic_year_id
    join public.term_results tr
      on tr.enrollment_id = e.id
     and tr.academic_year_id = rp.academic_year_id
     and tr.round = rp.round
    where e.student_id = v_student_id
      and e.academic_year_id = rp.academic_year_id
      and rp.is_published
      and tr.status in ('approved', 'closed')
      and tr.decision <> 'incomplete'
  ), '[]'::jsonb);
end;
$$;

create or replace function public.student_portal_result_publication_status()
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
      'academic_year_id', y.id,
      'academic_year', coalesce(y.name_ar, y.label, y.code),
      'round', tr.round::text,
      'examination_period', case tr.round
        when 'first' then 'الدور الأول'
        when 'second' then 'الدور الثاني'
      end,
      'status', case
        when rp.is_published
          and tr.status in ('approved', 'closed')
          and tr.decision <> 'incomplete' then 'published'
        when rp.published_at is not null and not rp.is_published
          then 'revoked'
        else 'unpublished'
      end,
      'published_at', rp.published_at,
      'updated_at', rp.updated_at
    ) order by y.start_date desc, tr.round)
    from public.term_results tr
    join public.student_enrollments e
      on e.id = tr.enrollment_id
     and e.academic_year_id = tr.academic_year_id
    join public.academic_years y on y.id = tr.academic_year_id
    left join public.result_publications rp
      on rp.enrollment_id = e.id
     and rp.academic_year_id = tr.academic_year_id
     and rp.round = tr.round
    where e.student_id = v_student_id
      and tr.status in ('approved', 'closed')
  ), '[]'::jsonb);
end;
$$;

-- Retain the existing student dashboard projection while replacing its
-- unfiltered result array with published data only.
do $$
begin
  if to_regprocedure('public.student_portal_data()') is not null
    and to_regprocedure('public.student_portal_data_unpublished_legacy()') is null then
    alter function public.student_portal_data()
      rename to student_portal_data_unpublished_legacy;
  end if;
end;
$$;
revoke all on function public.student_portal_data_unpublished_legacy()
  from public, anon, authenticated, service_role;

create or replace function public.student_portal_data()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, app, extensions, pg_temp
as $$
declare
  v_student_id uuid := app.current_student_portal_id();
  v_academic_year_id uuid;
  v_data jsonb;
  v_published_results jsonb;
  v_current_results jsonb;
begin
  if v_student_id is null then
    return null;
  end if;

  v_data := public.student_portal_data_unpublished_legacy();
  if v_data is null then
    return null;
  end if;
  v_published_results := public.student_portal_published_results();

  select e.academic_year_id into v_academic_year_id
  from public.student_enrollments e
  join public.academic_years y on y.id = e.academic_year_id
  where e.student_id = v_student_id
  order by y.is_current desc nulls last,
    e.enrollment_date desc nulls last,
    e.created_at desc
  limit 1;

  select coalesce(jsonb_agg(
    subject.value || jsonb_build_object(
      'academic_year_id', result.value->'academic_year_id',
      'academic_year', result.value->'academic_year',
      'round', result.value->'round',
      'examination_period', result.value->'examination_period'
    )
  ), '[]'::jsonb)
  into v_current_results
  from jsonb_array_elements(v_published_results) as result(value)
  cross join lateral jsonb_array_elements(result.value->'subjects') as subject(value)
  where result.value->>'academic_year_id' = v_academic_year_id::text;

  v_data := jsonb_set(v_data, '{results}', v_current_results, true);
  v_data := jsonb_set(v_data, '{published_results}', v_published_results, true);
  v_data := jsonb_set(
    v_data,
    '{publication_status}',
    public.student_portal_result_publication_status(),
    true
  );
  return v_data;
end;
$$;

revoke all on function public.list_result_publication_students(uuid, uuid, app.exam_round)
  from public, anon, authenticated;
grant execute on function public.list_result_publication_students(uuid, uuid, app.exam_round)
  to authenticated;
revoke all on function public.set_result_publication(uuid, uuid, app.exam_round, uuid[], boolean)
  from public, anon, authenticated;
grant execute on function public.set_result_publication(uuid, uuid, app.exam_round, uuid[], boolean)
  to authenticated;
revoke all on function public.student_portal_published_results()
  from public, anon, authenticated;
grant execute on function public.student_portal_published_results()
  to authenticated;
revoke all on function public.student_portal_result_publication_status()
  from public, anon, authenticated;
grant execute on function public.student_portal_result_publication_status()
  to authenticated;
revoke all on function public.student_portal_data()
  from public, anon, authenticated;
grant execute on function public.student_portal_data()
  to authenticated;

notify pgrst, 'reload schema';
