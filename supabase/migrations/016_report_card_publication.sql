-- Publish report cards through the existing result_publications state.
-- Publication readiness and student access are based on the matched file,
-- never on term_results or grade approval.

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
    true,
    null::text,
    null::text,
    coalesce(rp.is_published, false),
    rp.published_at,
    rp.updated_at
  from public.student_enrollments e
  join public.students s on s.id = e.student_id
  join public.classes c on c.id = e.class_id
  join public.academic_years y on y.id = e.academic_year_id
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
    select count(*) into v_target_count
    from public.student_enrollments e
    join public.classes c on c.id = e.class_id
    join public.academic_years y on y.id = e.academic_year_id
    join public.students s on s.id = e.student_id
    where e.academic_year_id = p_academic_year_id
      and e.class_id = p_class_id
      and e.student_id = any(p_student_ids)
      and c.school_id = v_school_id
      and y.school_id = v_school_id
      and s.school_id = v_school_id;
    if v_target_count <> cardinality(p_student_ids) then
      raise exception 'يتضمن الاختيار طالبًا خارج الفصل أو غير مسجل فيه حاليًا.';
    end if;

    if p_is_published and exists (
      select 1
      from unnest(p_student_ids) as requested(student_id)
      where not exists (
        select 1
        from public.student_enrollments e
        join public.result_report_cards r
          on r.enrollment_id = e.id
         and r.student_id = e.student_id
         and r.academic_year_id = e.academic_year_id
         and r.class_id = e.class_id
         and r.round = p_round
         and r.match_status = 'matched'
        join public.attachments a
          on a.id = r.attachment_id
         and not a.is_deleted
         and a.entity_type in ('student', 'students')
         and a.entity_id = e.student_id::text
        where e.student_id = requested.student_id
          and e.academic_year_id = p_academic_year_id
          and e.class_id = p_class_id
      )
    ) then
      raise exception 'لا يمكن نشر طالب لا يملك صحيفة مطابقة ومرفقة.';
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
          and (p_student_ids is null or e.student_id = any(p_student_ids))
          and exists (
            select 1
            from public.result_report_cards r
            join public.attachments a on a.id = r.attachment_id
            where r.enrollment_id = e.id
              and r.student_id = e.student_id
              and r.academic_year_id = p_academic_year_id
              and r.class_id = p_class_id
              and r.round = p_round
              and r.match_status = 'matched'
              and not a.is_deleted
              and a.entity_type in ('student', 'students')
              and a.entity_id = e.student_id::text
          )
        )
        or (
          not p_is_published
          and (
            (
              p_student_ids is not null
              and e.student_id = any(p_student_ids)
            )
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
    if p_student_ids is null then
      v_target_count := v_target_count + 1;
    end if;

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
          then 'نشر صحيفة نتيجة طالب في بوابة الطلاب'
          else 'سحب نشر صحيفة نتيجة طالب من بوابة الطلاب'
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
    raise exception 'لا توجد صحائف مطابقة قابلة للنشر في النطاق المحدد.';
  end if;

  return jsonb_build_object(
    'affected_count', v_affected_count,
    'requested_count', v_target_count,
    'is_published', p_is_published
  );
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
      'academic_year', coalesce(y.name_ar, y.label, y.code),
      'class_id', r.class_id,
      'round', r.round::text,
      'examination_period', case r.round
        when 'first' then 'الدور الأول'
        when 'second' then 'الدور الثاني'
      end,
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
    where r.student_id = v_student_id
      and r.match_status = 'matched'
      and not a.is_deleted
      and rp.is_published
  ), '[]'::jsonb);
end;
$$;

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
  v_data := jsonb_set(
    v_data,
    '{published_report_cards}',
    public.student_portal_report_cards(),
    true
  );
  return v_data;
end;
$$;

create or replace function app.can_access_report_card_object(
  p_storage_path text
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, app, pg_temp
as $$
  select exists (
    select 1
    from public.attachments a
    where a.bucket = 'attachments'
      and a.storage_path = p_storage_path
      and not a.is_deleted
      and app.is_active_user()
      and a.school_id = app.current_school_id()
      and app.has_perm('results.publish')
      and exists (
        select 1
        from public.result_report_cards r
        where r.attachment_id = a.id
      )
  ) or exists (
    select 1
    from public.result_report_cards r
    join public.attachments a on a.id = r.attachment_id
    join public.result_publications rp
      on rp.enrollment_id = r.enrollment_id
     and rp.academic_year_id = r.academic_year_id
     and rp.round = r.round
    where r.student_id = app.current_student_portal_id()
      and r.match_status = 'matched'
      and a.bucket = 'attachments'
      and a.storage_path = p_storage_path
      and not a.is_deleted
      and rp.is_published
  );
$$;

revoke all on function app.can_access_report_card_object(text)
  from public, anon, authenticated;
grant execute on function app.can_access_report_card_object(text)
  to authenticated;

revoke all on function public.student_portal_report_cards()
  from public, anon, authenticated;
grant execute on function public.student_portal_report_cards()
  to authenticated;
revoke all on function public.student_portal_data()
  from public, anon, authenticated;
grant execute on function public.student_portal_data()
  to authenticated;

drop policy if exists "published student report card access"
  on storage.objects;
create policy "published student report card access"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'attachments'
    and app.can_access_report_card_object(storage.objects.name)
  );

notify pgrst, 'reload schema';
