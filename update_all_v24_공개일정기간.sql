-- ============================================================================
-- update_all_v24_공개일정기간.sql
-- 기간으로 조회하는 공개 일정 함수 as_public_schedule(p_from, p_to) 추가
--   - p_from ~ p_to 와 기간이 겹치는 모든 운영 단위(as_terms)의 강좌를 반환
--   - dates, date_periods 는 p_from ~ p_to 안의 날짜만 넣음
--   - p_from, p_to 가 null 이면 p_from = 오늘, p_to = 오늘부터 60일째(= 오늘 + 59일)
--   - 반환 항목과 권한은 v22 와 같음 (입금 계좌·학생 정보 없음)
--   - 기존 as_public_schedule(p_term bigint) 는 그대로 둠
-- 여러 번 실행해도 안전합니다. DB 실행은 선생님이 Supabase SQL Editor 에서 직접 하세요.
--
-- 참고: 인자에 기본값을 두지 않았습니다. 기본값이 있으면 인자 없이 호출(빈 본문)할 때
--       기존 함수와 구분되지 않아 호출이 모호해집니다.
--       허브는 항상 두 키를 보내세요: {"p_from": null, "p_to": null} 도 같은 기본 기간입니다.
-- ============================================================================
create or replace function as_public_schedule(p_from date, p_to date) returns json
language sql stable security definer set search_path = public, extensions as $$
  with rng as (
    select coalesce(p_from, current_date) as f,
           coalesce(p_to, coalesce(p_from, current_date) + 59) as t
  ),
  tids as (
    select x.id from as_terms x cross join rng
     where x.start_date is not null and x.end_date is not null
       and x.start_date <= rng.t and x.end_date >= rng.f
  ),
  rows_all as (
    -- 일반강좌(슬롯 없음): 강좌 한 줄
    select c.id as course_id, c.term_id, 0 as seq, ty.name as type_name, c.title as subject,
           te.name as teacher, c.days, c.period, c.day_periods,
           case when c.date_periods is null then null else
             (select jsonb_object_agg(e.key, e.value) from jsonb_each(c.date_periods) e, rng
               where e.key::date between rng.f and rng.t) end as date_periods,
           c.room,
           array(select d from unnest(c.dates) d, rng where d between rng.f and rng.t order by d) as dates,
           c.status, c.grades
      from as_courses c
      join as_types ty on ty.code = c.type_code
      join as_teachers te on te.id = c.teacher_id
     where c.term_id in (select id from tids)
       and c.status <> 'cancelled'
       and not exists (select 1 from as_course_slots s where s.course_id = c.id)
    union all
    -- 강사 구성(슬롯) 강좌: 과목·강사마다 한 줄
    select c.id, c.term_id, s.seq, ty.name, s.subject,
           te.name, s.days, s.period, s.day_periods,
           case when s.date_periods is null then null else
             (select jsonb_object_agg(e.key, e.value) from jsonb_each(s.date_periods) e, rng
               where e.key::date between rng.f and rng.t) end as date_periods,
           c.room,
           array(select d from unnest(c.dates) d, rng where d between rng.f and rng.t order by d) as dates,
           c.status, c.grades
      from as_course_slots s
      join as_courses c on c.id = s.course_id
      join as_types ty on ty.code = c.type_code
      join as_teachers te on te.id = s.teacher_id
     where c.term_id in (select id from tids)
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

-- 권한: 공개 키(anon)와 로그인 사용자가 호출할 수 있습니다.
grant execute on function as_public_schedule(date, date) to anon, authenticated;

-- ============================================================================
-- [허브 호출 예시]
--   POST {SUPABASE_URL}/rest/v1/rpc/as_public_schedule
--   apikey: {SUPABASE_ANON_KEY}
--   본문: {"p_from": "2027-01-01", "p_to": "2027-01-31"}
--
-- [확인 방법] p_from=2027-01-01, p_to=2027-01-31 로 호출하면
--   1월 금공반 강좌 2개가 나오고, 각 강좌의 dates 는 1월 안의 10일씩이어야 합니다.
-- ============================================================================
