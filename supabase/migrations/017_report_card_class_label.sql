-- Add the class display name to the authenticated student report-card projection.
-- The label is derived from each report card's own class, not current enrollment.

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
      'class_name', concat_ws(
        ' - ',
        nullif(btrim(g.name_ar), ''),
        coalesce(
          nullif(btrim(c.section_name), ''),
          nullif(btrim(c.section_code), ''),
          nullif(btrim(c.name_ar), '')
        )
      ),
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
    join public.classes c
      on c.id = r.class_id
     and c.school_id = r.school_id
     and c.academic_year_id = r.academic_year_id
    join public.school_grades g
      on g.id = c.grade_id
     and g.school_id = r.school_id
    where r.student_id = v_student_id
      and r.match_status = 'matched'
      and not a.is_deleted
      and rp.is_published
  ), '[]'::jsonb);
end;
$$;

revoke all on function public.student_portal_report_cards()
  from public, anon, authenticated;
grant execute on function public.student_portal_report_cards()
  to authenticated;

notify pgrst, 'reload schema';
