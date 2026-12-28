-- v32: 보강 교시 지정 + 이미 수업이 있는 날에 추가 보강
--  1) 보강에 교시를 정할 수 있습니다. (예: 1/20 1·2교시 결강 → 1/21 5·6교시 보강)
--  2) 이미 수업이 있는 날도 교시가 겹치지 않으면 보강을 하나 더 넣을 수 있습니다.
--  3) 수당 계산에서 '보강 미정' 결강이 두 번 빠지던 문제를 고쳤습니다.
-- 먼저 v31 까지 실행되어 있어야 합니다. 여러 번 실행해도 됩니다.

begin;

alter table as_class_changes add column if not exists new_period text    not null default '';      -- 보강 교시 (빈 값 = 원래 교시 그대로)
alter table as_class_changes add column if not exists extra      boolean not null default false;   -- 이미 수업이 있는 날에 더하는 보강 (as_courses.dates 에는 넣지 않음)

-- 교시 글자에서 교시 번호만: '5·6교시 (13:30~15:20)' → {5,6}
create or replace function as_period_nums(p text) returns int[]
language sql immutable as $$
  select coalesce(array_agg(distinct m[1]::int), '{}'::int[]) from regexp_matches(split_part(coalesce(p, ''), '교시', 1), '[0-9]+', 'g') m
$$;

-- 이 강좌가 실제로 여는 수업 목록 (수업일 + 같은 날 추가 보강). eff = 팀티칭 과목을 따질 날짜
create or replace function as_course_sessions(p_course bigint) returns table(d date, eff date, period text, extra boolean)
language sql stable security definer set search_path = public, extensions as $$
  select x.d, case when k.id is not null and not exists (select 1 from as_course_slots s where s.course_id = c.id and as_slot_on(s, x.d)) then k.orig_date else x.d end,
         coalesce(k.new_period, ''), false
    from as_courses c cross join lateral unnest(c.dates) as x(d)
    left join lateral (select * from as_class_changes q where q.course_id = c.id and q.new_date = x.d and not q.extra order by q.orig_date limit 1) k on true
   where c.id = p_course
  union all
  select k.new_date, k.orig_date, k.new_period, true from as_class_changes k where k.course_id = p_course and k.extra and k.new_date is not null
$$;
revoke all on function as_course_sessions(bigint) from public, anon, authenticated;

-- 내부: 보강일·보강 교시 넣기/바꾸기/없애기 (p_new 가 null 이면 보강 미정으로)
drop function if exists as_do_makeup(bigint, date);
create or replace function as_do_makeup(p_change bigint, p_new date, p_period text default '') returns void
language plpgsql security definer set search_path = public, extensions as $$
declare ch as_class_changes%rowtype; c as_courses%rowtype; v_txt text; v_per text := btrim(coalesce(p_period, '')); v_extra boolean := false; v_ns int; v_nums int[]; v_busy int[];
begin
  select * into ch from as_class_changes where id = p_change for update;
  select * into c from as_courses where id = ch.course_id for update;
  if v_per <> '' and cardinality(as_period_nums(v_per)) = 0 then raise exception '보강 교시를 확인해 주세요. 예: 5·6교시'; end if;
  v_ns := greatest(1, round(coalesce(c.hours, as_pay_hours(c.period)))::int);
  -- 같은 날이면 교시만 바꿈 (출석 기록은 그대로)
  if p_new is not null and p_new = ch.new_date and not ch.extra then
    update as_class_changes set new_period = v_per where id = p_change; return;
  end if;
  v_txt := ch.content;
  if ch.new_date is not null and p_new is distinct from ch.new_date then     -- 기존 보강일 걷어내기
    if ch.extra then
      delete from as_attendance where course_id = c.id and date = ch.new_date and slot > v_ns;
    else
      if exists (select 1 from as_class_changes where course_id = c.id and new_date = ch.new_date and extra) then
        raise exception '이 보강일에 추가된 다른 보강이 있습니다. 그 보강을 먼저 옮겨 주세요.';
      end if;
      v_txt := coalesce(nullif(c.contents->>ch.new_date::text, ''), v_txt);
      c.dates := array_remove(c.dates, ch.new_date);
      c.contents := c.contents - ch.new_date::text;
      delete from as_attendance where course_id = c.id and date = ch.new_date;
    end if;
  end if;
  if p_new is not null then
    if p_new = ch.orig_date then raise exception '보강 날짜가 결강한 날과 같습니다.'; end if;
    if p_new = any (c.dates) then                          -- 이미 수업이 있는 날: 겹치지 않는 교시로만 추가
      v_nums := as_period_nums(v_per);
      if cardinality(v_nums) = 0 then raise exception '그 날은 이미 이 강좌의 수업일입니다. 보강할 교시를 골라 주세요.'; end if;
      if exists (select 1 from as_class_changes where course_id = c.id and new_date = p_new and extra and id <> p_change) then
        raise exception '그 날에는 이미 추가 보강이 있습니다. 하루에 하나만 넣을 수 있습니다.';
      end if;
      -- 그 날의 원래 교시 (보강일이면 보강 교시, 팀티칭이면 과목들의 교시를 합침)
      select coalesce(array_agg(n), '{}') into v_busy from as_course_sessions(c.id) x
        cross join lateral (
          select coalesce(nullif(x.period, ''), nullif(c.date_periods ->> x.d::text, ''), nullif(c.day_periods ->> extract(isodow from x.d)::int::text, ''), c.period) as p
           where x.period <> '' or not exists (select 1 from as_course_slots s where s.course_id = c.id)
          union all
          select coalesce(nullif(s.date_periods ->> x.eff::text, ''), nullif(s.day_periods ->> extract(isodow from x.eff)::int::text, ''), s.period)
            from as_course_slots s where s.course_id = c.id and x.period = '' and as_slot_on(s, x.eff)
        ) q cross join lateral unnest(as_period_nums(q.p)) n
       where x.d = p_new and not x.extra;
      if v_nums && v_busy then raise exception '그 날 원래 수업과 교시가 겹칩니다. 다른 교시를 골라 주세요.'; end if;
      v_extra := true;
    else
      if exists (select 1 from as_class_changes where course_id = c.id and orig_date = p_new) then
        raise exception '그 날은 결강 처리된 날입니다.';
      end if;
      c.dates := array(select d from unnest(c.dates || p_new) d order by d);
      if v_txt <> '' then c.contents := c.contents || jsonb_build_object(p_new::text, v_txt); end if;
    end if;
  end if;
  update as_courses set dates = c.dates, contents = c.contents where id = c.id;
  update as_class_changes set new_date = p_new, content = v_txt, extra = v_extra, new_period = case when p_new is null then '' else v_per end where id = p_change;
end $$;
revoke all on function as_do_makeup(bigint, date, text) from public, anon, authenticated;

drop function if exists as_cancel_class(uuid, bigint, date, text, date);
create or replace function as_cancel_class(p_token uuid, p_course bigint, p_date date, p_reason text, p_new date, p_period text default '') returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare a record; c as_courses%rowtype; v_id bigint;
begin
  select * into a from as_auth(p_token);
  select * into c from as_courses where id = p_course for update;
  if not found then raise exception '강좌를 찾을 수 없습니다.'; end if;
  if a.o_role <> 'teacher' or (not a.o_admin and c.teacher_id <> a.o_uid) then
    raise exception '담당 교사 또는 관리자만 결강·보강을 처리할 수 있습니다.';
  end if;
  if not (p_date = any (c.dates)) then raise exception '이 강좌의 수업일이 아닙니다.'; end if;
  if exists (select 1 from as_class_changes where course_id = p_course and new_date = p_date) then
    raise exception '보강일입니다. 보강 날짜를 바꾸거나 없애 주세요.';
  end if;
  insert into as_class_changes (course_id, orig_date, reason, content, created_by)
  values (p_course, p_date, btrim(coalesce(p_reason, '')), coalesce(c.contents->>p_date::text, ''), a.o_uid)
  returning id into v_id;
  update as_courses set dates = array_remove(dates, p_date), contents = contents - p_date::text where id = p_course;
  delete from as_attendance where course_id = p_course and date = p_date;
  if p_new is not null then perform as_do_makeup(v_id, p_new, p_period); end if;
  return v_id;
  perform as_audit_add('teacher', a.o_uid, '결강 처리', p_course, null, to_char(p_date, 'FMMM/FMDD') || coalesce(' → 보강 ' || to_char(p_new, 'FMMM/FMDD'), ' (보강 미정)') || coalesce(' · ' || p_reason, ''));
end $$;

drop function if exists as_set_makeup(uuid, bigint, date);
create or replace function as_set_makeup(p_token uuid, p_change bigint, p_new date, p_period text default '') returns void
language plpgsql security definer set search_path = public, extensions as $$
declare a record; c as_courses%rowtype;
begin
  select * into a from as_auth(p_token);
  select c2.* into c from as_courses c2 join as_class_changes ch on ch.course_id = c2.id where ch.id = p_change;
  if not found then raise exception '결강 기록을 찾을 수 없습니다.'; end if;
  if a.o_role <> 'teacher' or (not a.o_admin and c.teacher_id <> a.o_uid) then
    raise exception '담당 교사 또는 관리자만 결강·보강을 처리할 수 있습니다.';
  end if;
  perform as_do_makeup(p_change, p_new, p_period);
end $$;

create or replace function as_att_owner(p_course bigint, p_teacher bigint, p_date date, p_slot int) returns boolean
language plpgsql stable security definer set search_path = public, extensions as $$
declare c as_courses%rowtype; v_ns int; v_day date; v_owner bigint; v_slot int := p_slot;
begin
  select * into c from as_courses where id = p_course;
  if not found or not (p_date = any (c.dates)) then return false; end if;
  v_ns := greatest(1, round(coalesce(c.hours, as_pay_hours(c.period)))::int);
  if p_slot < 1 or p_slot > v_ns * 2 then return false; end if;
  -- 보강일에 따로 정한 과목이 없으면 원래 수업일의 과목을 따름
  v_day := p_date;
  if p_slot > v_ns then                                   -- 같은 날 추가 보강 칸: 결강한 날의 과목을 따름
    select k.orig_date into v_day from as_class_changes k where k.course_id = p_course and k.new_date = p_date and k.extra;
    if v_day is null then return false; end if;
    v_slot := p_slot - v_ns;
  elsif not exists (select 1 from as_course_slots s where s.course_id = p_course and as_slot_on(s, p_date)) then
    select k.orig_date into v_day from as_class_changes k where k.course_id = p_course and k.new_date = p_date and not k.extra order by k.orig_date limit 1;
    if v_day is null then return false; end if;
  end if;
  with x as (
    select s.seq, s.teacher_id,
           split_part(coalesce(nullif(s.date_periods ->> v_day::text, ''), nullif(s.day_periods ->> extract(isodow from v_day)::int::text, ''), s.period, ''), '교시', 1) as p
      from as_course_slots s where s.course_id = p_course and as_slot_on(s, v_day)
  ), y as (
    select x.seq, x.teacher_id, z.cnt, z.first from x cross join lateral (
      select count(distinct m[1])::int as cnt, coalesce(min(m[1]::int), 99) as first from regexp_matches(x.p, '[0-9]+', 'g') m) z
  ), o as (
    select y.teacher_id, y.cnt, row_number() over w - 1 as idx, sum(y.cnt) over w as upto, count(*) over () as k, sum(y.cnt) over () as total
      from y window w as (order by y.first, y.seq)
  )
  -- 칸 수가 그날 전체 교시 수와 같으면 한 칸 = 한 교시, 아니면 칸을 과목 수로 고르게 나눔 (예: 2칸·2과목 → 앞 칸 / 뒤 칸)
  select o.teacher_id into v_owner from o
   where case when o.total = v_ns then v_slot > o.upto - o.cnt and v_slot <= o.upto
              else o.idx = floor((v_slot - 1) * o.k::numeric / v_ns) end;
  return coalesce(v_owner = p_teacher, false);
end $$;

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
    update as_class_changes set new_date = null, new_period = '', extra = false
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
                         'new_date', ch.new_date, 'new_period', ch.new_period, 'extra', ch.extra, 'content', ch.content, 'reason', ch.reason, 'by', te.name, 'at', ch.created_at) order by ch.orig_date), '[]'::json)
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
               'hours', c.hours, 'contents', c.contents, 'pay_account', case when a.o_role = 'teacher' and (a.o_admin or c.teacher_id = a.o_uid) then c.pay_account else '' end,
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

-- 수당: 실제 여는 수업 목록(as_course_sessions)으로 횟수와 시수를 계산. 결강은 이미 수업일에서 빠져 있으므로 다시 빼지 않음
create or replace function as_get_pay(p_token uuid, p_term bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a record; v_rate int; v_a json; v_b json;
begin
  select * into a from as_auth(p_token);
  if not a.o_admin then raise exception '관리자와 부관리자만 열람할 수 있습니다.'; end if;
  select pay_rate into v_rate from as_terms where id = p_term;
  -- 일반 강좌: 강좌 한 줄 (v25 기준과 동일)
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
      select count(*) as lessons,
             coalesce(sum(case when x.period <> '' then as_pay_hours(x.period) else gc_hr(c, x.d) end), 0) as hours
        from as_course_sessions(c.id) x
    ) z
   where c.term_id = p_term and c.status <> 'cancelled'
     and not exists (select 1 from as_course_slots s where s.course_id = c.id);
  -- 팀티칭: 강사(과목)마다 한 줄. 날짜별 교시가 지정된 날짜만 수업으로 계산 (v26)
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
      select count(*) as lessons, coalesce(sum(as_slot_hr(s, c, x.eff)), 0) as hours
        from as_course_sessions(c.id) x where as_slot_on(s, x.eff)
    ) z
   where c.term_id = p_term and c.status <> 'cancelled';
  return (v_a::jsonb || v_b::jsonb)::json;
end $$;

commit;

notify pgrst, 'reload schema';
