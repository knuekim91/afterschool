-- v26: 팀티칭 강사 수당 계산 수정 — 날짜별 교시가 지정된 강사는 그 날짜에만 수업으로 셉니다.
-- 예: 1/11 국어(이점희)를 체크 해제하면 그 날은 수당·수업 시수에서 제외됩니다.
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)
--
-- 규칙
--  · 강사에게 날짜별 교시(date_periods)가 하나라도 있으면: 그 목록에 있는 날짜만 수업으로 셉니다.
--  · 날짜별 교시가 없으면: 기존처럼 요일 조건에 맞는 모든 수업 날짜를 셉니다.

create or replace function as_slot_on(s as_course_slots, d date) returns boolean
language sql stable as $$
  select extract(isodow from d)::int = any(s.days)
     and (s.date_periods is null or s.date_periods = '{}'::jsonb or nullif(s.date_periods ->> d::text, '') is not null)
$$;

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
      select coalesce(array_length(c.dates, 1), 0)
             - (select count(*) from as_class_changes k where k.course_id = c.id)
             + (select count(*) from as_class_changes k where k.course_id = c.id and k.new_date is not null) as lessons,
             (select coalesce(sum(gc_hr(c, x)), 0) from unnest(c.dates) x)
           - (select coalesce(sum(gc_hr(c, k.orig_date)), 0) from as_class_changes k where k.course_id = c.id)
           + (select coalesce(sum(gc_hr(c, k.new_date)), 0) from as_class_changes k where k.course_id = c.id and k.new_date is not null) as hours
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
      select (select count(*) from unnest(c.dates) x where as_slot_on(s, x))
           - (select count(*) from as_class_changes k where k.course_id = c.id and as_slot_on(s, k.orig_date))
           + (select count(*) from as_class_changes k where k.course_id = c.id and k.new_date is not null and as_slot_on(s, k.new_date)) as lessons,
             (select coalesce(sum(as_slot_hr(s, c, x)), 0) from unnest(c.dates) x where as_slot_on(s, x))
           - (select coalesce(sum(as_slot_hr(s, c, k.orig_date)), 0) from as_class_changes k where k.course_id = c.id and as_slot_on(s, k.orig_date))
           + (select coalesce(sum(as_slot_hr(s, c, k.new_date)), 0) from as_class_changes k where k.course_id = c.id and k.new_date is not null and as_slot_on(s, k.new_date)) as hours
    ) z
   where c.term_id = p_term and c.status <> 'cancelled';
  return (v_a::jsonb || v_b::jsonb)::json;
end $$;

notify pgrst, 'reload schema';

-- 확인 방법 (선택): 1/11 국어(이점희)가 빠졌는지 수당지급표에서 확인
