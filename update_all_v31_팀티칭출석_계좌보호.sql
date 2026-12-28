-- v31: 팀티칭 강사 출석 입력 + 입금 계좌 노출 차단
--  1) 팀티칭 강사는 '본인이 수업하는 칸'의 출석만 입력할 수 있습니다. (대표 교사·관리자는 지금처럼 전체 입력)
--     결강·보강 처리와 수강생 지정은 지금처럼 대표 교사·관리자만 할 수 있습니다.
--  2) 강사 입금 계좌는 관리자·대표 교사·본인에게만 보냅니다. (학생과 다른 교사에게는 빈 값)
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)
-- 저장된 데이터는 바꾸지 않습니다. 여러 번 실행해도 됩니다.

begin;

-- 이 날짜의 이 칸을 이 교사가 수업하는지 (화면의 dayCells 와 같은 규칙)
create or replace function as_att_owner(p_course bigint, p_teacher bigint, p_date date, p_slot int) returns boolean
language plpgsql stable security definer set search_path = public, extensions as $$
declare c as_courses%rowtype; v_ns int; v_day date; v_owner bigint;
begin
  select * into c from as_courses where id = p_course;
  if not found or not (p_date = any (c.dates)) then return false; end if;
  v_ns := greatest(1, round(coalesce(c.hours, as_pay_hours(c.period)))::int);
  if p_slot < 1 or p_slot > v_ns then return false; end if;
  -- 보강일에 따로 정한 과목이 없으면 원래 수업일의 과목을 따름
  v_day := p_date;
  if not exists (select 1 from as_course_slots s where s.course_id = p_course and as_slot_on(s, p_date)) then
    select k.orig_date into v_day from as_class_changes k where k.course_id = p_course and k.new_date = p_date order by k.orig_date limit 1;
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
   where case when o.total = v_ns then p_slot > o.upto - o.cnt and p_slot <= o.upto
              else o.idx = floor((p_slot - 1) * o.k::numeric / v_ns) end;
  return coalesce(v_owner = p_teacher, false);
end $$;
revoke all on function as_att_owner(bigint, bigint, date, int) from public, anon, authenticated;

create or replace function as_set_attendance(p_token uuid, p_course bigint, p_items json) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare a record; c as_courses%rowtype; n int := 0; it record; v_all boolean;
begin
  select * into a from as_auth(p_token);
  select * into c from as_courses where id = p_course;
  if not found then raise exception '강좌를 찾을 수 없습니다.'; end if;
  v_all := a.o_role = 'teacher' and (a.o_admin or c.teacher_id = a.o_uid);
  if a.o_role <> 'teacher' or (not v_all and not exists (select 1 from as_course_slots s where s.course_id = p_course and s.teacher_id = a.o_uid)) then
    raise exception '담당 교사 또는 관리자만 출석을 입력할 수 있습니다.';
  end if;
  for it in
    select x.s, x.d, coalesce(x.slot, 1) as slot, btrim(coalesce(x.m, '')) as m
      from json_to_recordset(p_items) as x(s bigint, d date, slot int, m text)
  loop
    if not v_all and not as_att_owner(p_course, a.o_uid, it.d, it.slot) then
      raise exception '본인이 수업하는 칸만 출석을 입력할 수 있습니다.';
    end if;
    if not exists (select 1 from as_enrollments where course_id = p_course and student_id = it.s) then
      raise exception '수강생이 아닌 학생이 포함되어 있습니다.';
    end if;
    if it.m = '' then
      delete from as_attendance where course_id = p_course and student_id = it.s and date = it.d and slot = it.slot;
    else
      insert into as_attendance (course_id, student_id, date, slot, mark)
      values (p_course, it.s, it.d, it.slot, left(it.m, 20))
      on conflict (course_id, student_id, date, slot) do update set mark = excluded.mark;
    end if;
    n := n + 1;
  end loop;
  perform as_audit_add('teacher', a.o_uid, '출석 입력', p_course, null,
    n || '칸 · ' || coalesce((select string_agg(distinct to_char(x.d, 'FMMM/FMDD'), ', ') from json_to_recordset(p_items) as x(d date)), ''));
  return n;
end $$;

create or replace function as_get_course_slots(p_token uuid, p_term bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a record; v json;
begin
  select * into a from as_auth(p_token);
  select coalesce(json_agg(json_build_object('course_id', s.course_id, 'seq', s.seq, 'subject', s.subject,
           'teacher_id', s.teacher_id, 'teacher_name', t.name, 'days', s.days, 'period', s.period,
           'day_periods', s.day_periods, 'date_periods', s.date_periods, 'pay_account', case when a.o_role = 'teacher' and (a.o_admin or c.teacher_id = a.o_uid or s.teacher_id = a.o_uid)
                                then s.pay_account else '' end) order by s.course_id, s.seq), '[]'::json)
    into v
    from as_course_slots s join as_courses c on c.id = s.course_id join as_teachers t on t.id = s.teacher_id
   where c.term_id = p_term;
  return v;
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

commit;

notify pgrst, 'reload schema';
