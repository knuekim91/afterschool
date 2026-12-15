-- ============================================================================
-- update_all_v23_공개일정.sql
-- as_public_schedule 의 p_term 이 null 일 때 "현재 운영 기간"을 자동으로 고릅니다.
-- 기존 함수의 반환 형식과 항목은 그대로입니다. 여러 번 실행해도 안전합니다.
-- DB 실행은 선생님이 Supabase SQL Editor 에서 직접 하세요.
-- ============================================================================

-- 현재 운영 단위 고르기 (내부용, 공개하지 않음)
-- 기준 순서
--   1) 오늘 날짜가 start_date ~ end_date 안에 드는 운영 단위 (여러 개면 id 가 가장 큰 것)
--   2) 1)이 없으면 오늘 이후에 시작하는 운영 단위 중 시작일이 가장 빠른 것
--   3) 1)·2)가 없으면 id 가 가장 큰(가장 최근에 만든) 운영 단위
-- 참고: as_settings 의 start_date·end_date 는 운영 단위(as_terms)와 연결되어 있지 않은
--       단일 값이라 기준으로 쓰지 않았습니다.
create or replace function as_current_term_id() returns bigint
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(
    (select x.id from as_terms x
      where current_date between x.start_date and x.end_date
      order by x.id desc limit 1),
    (select x.id from as_terms x
      where x.start_date >= current_date
      order by x.start_date asc, x.id desc limit 1),
    (select x.id from as_terms x order by x.id desc limit 1)
  );
$$;
revoke execute on function as_current_term_id() from public, anon, authenticated;

-- 공개 일정 함수 (v22 와 같은 항목, p_term null 일 때만 기준이 바뀝니다)
create or replace function as_public_schedule(p_term bigint default null) returns json
language sql stable security definer set search_path = public, extensions as $$
  with tid as (
    select coalesce(p_term, as_current_term_id()) as id
  ),
  rows_all as (
    -- 일반강좌(슬롯 없음): 강좌 한 줄
    select c.id as course_id, c.term_id, 0 as seq, ty.name as type_name, c.title as subject,
           te.name as teacher, c.days, c.period, c.day_periods, c.date_periods,
           c.room, c.dates, c.status, c.grades
      from as_courses c
      join as_types ty on ty.code = c.type_code
      join as_teachers te on te.id = c.teacher_id
     where c.term_id = (select id from tid)
       and c.status <> 'cancelled'
       and not exists (select 1 from as_course_slots s where s.course_id = c.id)
    union all
    -- 강사 구성(슬롯) 강좌: 과목·강사마다 한 줄
    select c.id, c.term_id, s.seq, ty.name, s.subject,
           te.name, s.days, s.period, s.day_periods, s.date_periods,
           c.room, c.dates, c.status, c.grades
      from as_course_slots s
      join as_courses c on c.id = s.course_id
      join as_types ty on ty.code = c.type_code
      join as_teachers te on te.id = s.teacher_id
     where c.term_id = (select id from tid)
       and c.status <> 'cancelled'
  )
  select coalesce(json_agg(json_build_object(
           'course_id', r.course_id,
           'term_id', r.term_id,
           'seq', r.seq,
           'type_name', r.type_name,
           'subject', r.subject,
           'teacher', r.teacher,
           'days', r.days,
           'period', r.period,
           'day_periods', r.day_periods,
           'date_periods', r.date_periods,
           'room', r.room,
           'dates', r.dates,
           'status', r.status,
           'grades', r.grades
         ) order by r.course_id, r.seq), '[]'::json)
    from rows_all r;
$$;

grant execute on function as_public_schedule(bigint) to anon, authenticated;

-- ============================================================================
-- 확인 방법
--   select as_current_term_id();          -- 지금 기준 운영 단위 id
--   select as_public_schedule(null);      -- 위 id 의 강좌가 나오는지 확인
-- ============================================================================
