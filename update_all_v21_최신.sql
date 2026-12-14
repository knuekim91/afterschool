-- 일반강좌 교시설정 추가 (v21). 여러 번 실행해도 안전합니다.

-- v21: 일반강좌 교시설정 (같은 교시 / 요일별 / 날짜별). day_periods: {"1":"1·2교시 (08:40~10:30)"} (1=월), date_periods: {"2027-01-11":"..."}
alter table as_courses add column if not exists day_periods jsonb;
alter table as_courses add column if not exists date_periods jsonb;

create or replace function gc_hr(c as_courses, d date) returns int
language sql stable as $$
  select case
    when nullif(c.date_periods ->> d::text, '') is not null then as_pay_hours(c.date_periods ->> d::text)
    when nullif(c.day_periods ->> extract(isodow from d)::int::text, '') is not null then as_pay_hours(c.day_periods ->> extract(isodow from d)::int::text)
    else (case when c.type_code in ('KA','KB') then 1 else 2 end) end
$$;

create or replace function as_save_course(p_token uuid, p_course json) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare
  a record; v_id bigint; v_teacher bigint; v_term bigint; old as_courses%rowtype;
  v_type text; v_title text; v_grades int[]; v_dates date[]; v_cap int; v_days int[]; v_period text;
  v_target text; v_level text; v_book text; v_goals text; v_hours numeric; v_contents jsonb; v_pay text; v_dp jsonb; v_dd jsonb;
begin
  select * into a from as_auth(p_token);
  if a.o_role <> 'teacher' then raise exception '교사만 사용할 수 있습니다.'; end if;
  v_id    := nullif(p_course->>'id', '')::bigint;
  if v_id is null then
    v_term := nullif(p_course->>'term_id', '')::bigint;
  else
    select term_id into v_term from as_courses where id = v_id;
  end if;
  if not exists (select 1 from as_terms where id = v_term) then
    raise exception '방과후학교(운영 단위)를 찾을 수 없습니다.';
  end if;
  if not a.o_admin and not (select case when t.course_open_from is not null and t.course_open_to is not null
                                       then current_date between t.course_open_from and t.course_open_to
                                       else t.course_open end
                            from as_terms t where t.id = v_term) then
    raise exception '지금은 강좌 개설·수정 기간이 아닙니다.';
  end if;

  v_type  := p_course->>'type_code';
  v_title := btrim(coalesce(p_course->>'title', ''));
  v_cap   := nullif(p_course->>'capacity', '')::int;
  v_grades := array(select x::int  from json_array_elements_text(coalesce(p_course->'grades', '[]'::json)) x order by 1);
  v_dates  := array(select x::date from json_array_elements_text(coalesce(p_course->'dates',  '[]'::json)) x order by 1);
  v_days   := array(select distinct x::int from json_array_elements_text(coalesce(p_course->'days', '[]'::json)) x order by 1);
  v_period := btrim(coalesce(p_course->>'period', ''));
  v_target := btrim(coalesce(p_course->>'target', ''));
  v_level  := btrim(coalesce(p_course->>'level', ''));
  v_book   := btrim(coalesce(p_course->>'textbook', ''));
  v_goals  := coalesce(p_course->>'goals', '');
  v_hours  := nullif(p_course->>'hours', '')::numeric;
  v_pay    := btrim(coalesce(p_course->>'pay_account', ''));
  if v_pay = '' then raise exception '입금 계좌번호를 입력해 주세요.'; end if;
  v_dp := case when json_typeof(p_course->'day_periods') = 'object' and (p_course->'day_periods')::text <> '{}' then (p_course->'day_periods')::jsonb end;
  v_dd := case when json_typeof(p_course->'date_periods') = 'object' and (p_course->'date_periods')::text <> '{}' then (p_course->'date_periods')::jsonb end;
  -- 날짜별 수업 내용: 강의 날짜에 있는 날만 남깁니다
  select coalesce(jsonb_object_agg(k, v), '{}'::jsonb) into v_contents
    from jsonb_each_text(coalesce((p_course->'contents')::jsonb, '{}'::jsonb)) as e(k, v)
   where k::date = any (v_dates) and btrim(v) <> '';

  if v_title = '' then raise exception '강좌명을 입력해 주세요.'; end if;
  if not exists (select 1 from as_types where code = v_type) then raise exception '강좌 유형을 선택해 주세요.'; end if;
  if coalesce(array_length(v_grades, 1), 0) = 0 then raise exception '수강 학년을 하나 이상 선택해 주세요.'; end if;
  if v_cap is not null and v_cap < 1 then raise exception '정원은 1명 이상이어야 합니다.'; end if;
  if coalesce(array_length(v_days, 1), 0) = 0 then
    select days into v_days from as_types where code = v_type;          -- 요일을 고르지 않으면 유형의 기본 요일
  end if;
  if exists (select 1 from unnest(v_days) d where d < 1 or d > 5) then raise exception '수업 요일은 월~금 중에서 골라 주세요.'; end if;

  v_teacher := case when a.o_admin then nullif(p_course->>'teacher_id', '')::bigint end;

  if v_id is null then
    insert into as_courses (term_id, type_code, title, teacher_id, room, grades, capacity, dates, days, period,
                            target, level, textbook, goals, hours, contents, pay_account, day_periods, date_periods)
    values (v_term, v_type, v_title, coalesce(v_teacher, a.o_uid), coalesce(p_course->>'room', ''), v_grades, v_cap, v_dates, v_days, v_period,
            v_target, v_level, v_book, v_goals, v_hours, v_contents, v_pay, v_dp, v_dd)
    returning id into v_id;
  else
    select * into old from as_courses where id = v_id for update;
    if not found then raise exception '강좌를 찾을 수 없습니다.'; end if;
    if not a.o_admin and old.teacher_id <> a.o_uid then raise exception '본인이 개설한 강좌만 수정할 수 있습니다.'; end if;
    if old.type_code <> v_type and exists (select 1 from as_enrollments where course_id = v_id) then
      raise exception '수강생이 있는 강좌는 유형을 바꿀 수 없습니다.';
    end if;
    if old.days is distinct from v_days and exists (select 1 from as_enrollments where course_id = v_id) then
      raise exception '수강생이 있는 강좌는 수업 요일을 바꿀 수 없습니다.';
    end if;
    update as_courses
       set type_code = v_type, title = v_title, teacher_id = coalesce(v_teacher, old.teacher_id),
           room = coalesce(p_course->>'room', ''), grades = v_grades, capacity = v_cap, dates = v_dates,
           days = v_days, period = v_period,
           target = v_target, level = v_level, textbook = v_book, goals = v_goals, hours = v_hours, contents = v_contents, day_periods = v_dp, date_periods = v_dd,
           pay_account = v_pay
     where id = v_id;
    -- 강좌 수정에서 날짜를 직접 바꾼 경우 결강·보강 기록을 맞춤
    delete from as_class_changes where course_id = v_id and orig_date = any (v_dates);          -- 결강일을 다시 넣음 → 결강 취소
    update as_class_changes set new_date = null
     where course_id = v_id and new_date is not null and not (new_date = any (v_dates));        -- 보강일을 뺌 → 보강 미정
    delete from as_attendance where course_id = v_id and not (date = any (v_dates));
  end if;
  return v_id;
end $$;

create or replace function as_get_state(p_token uuid, p_term bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a record; me json;
begin
  select * into a from as_auth(p_token);
  perform as_log_access(a.o_role, a.o_uid);
  if a.o_role = 'student' then
    select json_build_object('role','student','id',s.id,'name',s.name,'grade',s.grade,'class',s.class,
                             'number',s.number,'must_change',s.must_change,'is_admin',false)
      into me from as_students s where s.id = a.o_uid;
  else
    select json_build_object('role','teacher','id',t.id,'name',t.name,'must_change',t.must_change,
                             'is_admin',(t.is_admin or t.is_manager),'is_super',t.is_admin,'is_manager',t.is_manager,'budget_mgr',t.budget_mgr,
                             'hr_grade',t.hr_grade,'hr_class',t.hr_class)
      into me from as_teachers t where t.id = a.o_uid;
  end if;

  return json_build_object(
    'me', me,
    'force_pw', (select x.force_pw_change from as_settings x where x.id = 1),
    'changes', (select coalesce(json_agg(json_build_object('id', ch.id, 'course_id', ch.course_id, 'orig_date', ch.orig_date,
                         'new_date', ch.new_date, 'reason', ch.reason, 'by', te.name, 'at', ch.created_at) order by ch.orig_date), '[]'::json)
                  from as_class_changes ch join as_courses c on c.id = ch.course_id
                  left join as_teachers te on te.id = ch.created_by
                 where c.term_id = p_term),
    'terms', (select coalesce(json_agg(row_to_json(x) order by x.id desc), '[]'::json) from as_terms x),
    'term', (select row_to_json(x) from as_terms x where x.id = p_term),
    'types', (select coalesce(json_agg(row_to_json(t) order by t.sort), '[]'::json) from as_types t),
    'type_dates', (select coalesce(json_agg(json_build_object('type_code', d.type_code, 'dates', d.dates)), '[]'::json)
                     from as_type_dates d where d.term_id = p_term),
    'courses', (
      select coalesce(json_agg(json_build_object(
               'id', c.id, 'type_code', c.type_code, 'title', c.title,
               'teacher_id', c.teacher_id, 'teacher_name', t.name, 'room', c.room,
               'grades', c.grades, 'capacity', c.capacity, 'status', c.status, 'dates', c.dates,
               'days', coalesce(c.days, ty.days), 'period', c.period, 'day_periods', c.day_periods, 'date_periods', c.date_periods,
               'target', c.target, 'level', c.level, 'textbook', c.textbook, 'goals', c.goals,
               'hours', c.hours, 'contents', c.contents, 'pay_account', c.pay_account,
               'enrolled', (select count(*) from as_enrollments e where e.course_id = c.id),
               'waiting',  (select count(*) from as_waitlist w where w.course_id = c.id)
             ) order by ty.sort, c.title, c.id), '[]'::json)
        from as_courses c
        join as_types ty   on ty.code = c.type_code
        join as_teachers t on t.id = c.teacher_id
       where c.term_id = p_term),
    'my', case when a.o_role = 'student' then (
            select coalesce(json_agg(json_build_object('course_id', e.course_id, 'assigned', e.assigned)), '[]'::json)
              from as_enrollments e where e.student_id = a.o_uid)
          else '[]'::json end,
    -- 학생 본인의 신청 대기: 강좌와 대기 순번
    'my_wait', case when a.o_role = 'student' then (
            select coalesce(json_agg(json_build_object('course_id', w.course_id,
                     'pos', (select count(*) from as_waitlist w2 where w2.course_id = w.course_id and (w2.at, w2.student_id) <= (w.at, w.student_id)))), '[]'::json)
              from as_waitlist w join as_courses c on c.id = w.course_id where w.student_id = a.o_uid and c.term_id = p_term)
          else '[]'::json end,
    -- 학생 본인의 출석 기록(보기 전용): [강좌, 날짜, 교시, 표시]
    'my_att', case when a.o_role = 'student' then (
            select coalesce(json_agg(json_build_array(x.course_id, x.date, x.slot, x.mark)), '[]'::json)
              from as_attendance x join as_courses c on c.id = x.course_id
             where x.student_id = a.o_uid and c.term_id = p_term)
          else '[]'::json end,
    'teachers', case when a.o_role = 'teacher' then (
            select coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'is_admin', t.is_admin, 'is_manager', t.is_manager,
                                     'hr_grade', t.hr_grade, 'hr_class', t.hr_class) order by t.name), '[]'::json) from as_teachers t)
          else '[]'::json end
  );
end $$;

create or replace function as_get_pay(p_token uuid, p_term bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a record; v_rate int; v_a json; v_b json;
begin
  select * into a from as_auth(p_token);
  if not a.o_admin then raise exception '관리자와 부관리자만 열람할 수 있습니다.'; end if;
  select pay_rate into v_rate from as_terms where id = p_term;
  -- 일반 강좌: 강좌 한 줄
  select coalesce(json_agg(json_build_object(
            'id', c.id, 'title', c.title, 'teacher', t.name, 'pay_account', c.pay_account, 'type_code', c.type_code,
            'grades_text', (select string_agg(g::text, ',' order by g) from unnest(c.grades) g),
            'grade_min', (select min(g) from unnest(c.grades) g),
            'period', c.period, 'lessons', z.lessons, 'hours', z.hours, 'amount', z.hours * coalesce(v_rate, 35000)
          ) order by (select min(g) from unnest(c.grades) g), c.title, c.id), '[]'::json)
    into v_a
    from as_courses c
    join as_teachers t on t.id = c.teacher_id
    cross join lateral (
      select coalesce(array_length(c.dates, 1), 0)
             - (select count(*) from as_class_changes k where k.course_id = c.id)
             + (select count(*) from as_class_changes k where k.course_id = c.id and k.new_date is not null) as lessons,
             (select coalesce(sum(gc_hr(c, x)), 0) from unnest(c.dates) x)
           - (select coalesce(sum(gc_hr(c, k.orig_date)), 0) from as_class_changes k where k.course_id = c.id)
           + (select coalesce(sum(gc_hr(c, k.new_date)), 0) from as_class_changes k where k.course_id = c.id and k.new_date is not null) as hours
    ) z
   where c.term_id = p_term and c.status <> 'cancelled'
     and not exists (select 1 from as_course_slots s where s.course_id = c.id);
  -- 팀티칭: 강사(과목)마다 한 줄. 날짜별로 교시를 계산(날짜별 지정 > 요일별 > 공통 교시)
  select coalesce(json_agg(json_build_object(
            'id', c.id, 'title', c.title || ' · ' || s.subject, 'teacher', t.name, 'pay_account', s.pay_account, 'type_code', c.type_code,
            'grades_text', (select string_agg(g::text, ',' order by g) from unnest(c.grades) g),
            'grade_min', (select min(g) from unnest(c.grades) g),
            'period', s.period, 'lessons', z.lessons, 'hours', z.hours, 'amount', z.hours * coalesce(v_rate, 35000)
          ) order by (select min(g) from unnest(c.grades) g), c.title, c.id, s.seq), '[]'::json)
    into v_b
    from as_course_slots s
    join as_courses c on c.id = s.course_id
    join as_teachers t on t.id = s.teacher_id
    cross join lateral (
      select (select count(*) from unnest(c.dates) x where extract(isodow from x)::int = any(s.days))
           - (select count(*) from as_class_changes k where k.course_id = c.id and extract(isodow from k.orig_date)::int = any(s.days))
           + (select count(*) from as_class_changes k where k.course_id = c.id and k.new_date is not null and extract(isodow from k.new_date)::int = any(s.days)) as lessons,
             (select coalesce(sum(as_slot_hr(s, c, x)), 0) from unnest(c.dates) x where extract(isodow from x)::int = any(s.days))
           - (select coalesce(sum(as_slot_hr(s, c, k.orig_date)), 0) from as_class_changes k where k.course_id = c.id and extract(isodow from k.orig_date)::int = any(s.days))
           + (select coalesce(sum(as_slot_hr(s, c, k.new_date)), 0) from as_class_changes k where k.course_id = c.id and k.new_date is not null and extract(isodow from k.new_date)::int = any(s.days)) as hours
    ) z
   where c.term_id = p_term and c.status <> 'cancelled';
  return (v_a::jsonb || v_b::jsonb)::json;
end $$;

notify pgrst, 'reload schema';
