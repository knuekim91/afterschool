-- ============================================================================
-- update_all_v22_공개일정.sql
-- 방과후 일정 중 "공개해도 되는 항목만" 읽기 전용으로 내보내는 함수 as_public_schedule
-- 허브(knuekim91/gbgc)의 방과후 캘린더가 호출합니다.
-- 여러 번 실행해도 안전합니다 (create or replace, grant 반복 가능).
-- DB 실행은 선생님이 Supabase SQL Editor 에서 직접 하세요.
-- ============================================================================

-- 공개 일정 함수
-- 운영 단위 선택 기준
--   p_term 이 null 이면: as_terms 에서 가장 최근(id 가 가장 큰) 운영 단위를 사용합니다.
--   앱의 기본 선택(운영 단위 목록을 최신순으로 보여 주고 첫 번째를 고름)과 같은 기준입니다.
--   as_settings 에는 운영 단위 id 가 없으므로 기준으로 쓰지 않습니다.
--   특정 운영 단위를 보려면 p_term 에 as_terms.id 를 넘기세요.
--
-- 반환 항목(이 밖의 열은 넣지 않습니다)
--   course_id, term_id, seq(슬롯 순번, 일반강좌는 0), type_name(강좌 유형 이름),
--   subject(과목명: 슬롯 과목 또는 일반강좌 강좌명), teacher(담당 교사 이름),
--   days(수업 요일 1=월…5=금), period(교시 안내), day_periods, date_periods,
--   room(강의실), dates(수업 날짜 목록), status(open/closed), grades(수강 학년)
--   - 취소된 강좌(status = 'cancelled')는 제외합니다.
--   - 강사 슬롯 구성이면 과목·강사마다 한 줄씩(강사 3명이면 3줄), 일반강좌는 한 줄입니다.
--
-- 절대 포함하지 않는 것: 입금 계좌(pay_account), 학생 이름·번호·학급, 수강생 명단,
--   pw_hash, 출결 기록, 교사 연락처, 감사 기록.
create or replace function as_public_schedule(p_term bigint default null) returns json
language sql stable security definer set search_path = public, extensions as $$
  with tid as (
    select coalesce(p_term, (select x.id from as_terms x order by x.id desc limit 1)) as id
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

-- 권한: 공개 키(anon)와 로그인 사용자가 이 함수만 호출할 수 있습니다.
grant execute on function as_public_schedule(bigint) to anon, authenticated;

-- 테이블 직접 조회는 계속 막혀 있어야 합니다. (정책을 추가하지 않습니다)
-- 내부 함수의 권한(revoke)은 기존 그대로 둡니다.

-- ============================================================================
-- [허브에서 호출하는 방법]
--   POST {SUPABASE_URL}/rest/v1/rpc/as_public_schedule
--   헤더: apikey: {SUPABASE_ANON_KEY}
--         Content-Type: application/json
--   본문: {"p_term": null}          -- 현재 운영 단위
--         {"p_term": 3}            -- 운영 단위 id 3
--   응답: [ { "course_id": 12, "term_id": 3, "seq": 0, "type_name": "자격A",
--             "subject": "자격증 대비", "teacher": "김재홍", "days": [1,2],
--             "period": "1·2교시 (08:40~10:30)", "day_periods": null,
--             "date_periods": null, "room": "301", "dates": ["2027-01-11", ...],
--             "status": "open", "grades": [1,2,3] }, ... ]
--   config.js 는 바꾸지 않습니다. 위 값은 허브가 자체 설정으로 가지고 있으면 됩니다.
--
-- [확인 방법]
--   1) 공개 키로 위 rpc 를 호출했을 때 응답에 "pay_account", 학생 이름·번호·학급,
--      "pw_hash" 가 없는지 확인합니다.
--   2) 공개 키로 /rest/v1/as_courses?select=* 를 호출하면 빈 결과 또는 거부가 나와야 합니다.
--      (같은 방식으로 as_course_slots, as_students 도 거부되어야 합니다.)
-- ============================================================================
