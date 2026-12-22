-- v30: 노종섭 강좌(36, 의사소통 역량 키우기)에 김재홍 강좌(32, 기본 수리능력 강화반) 수강생 명단을 똑같이 넣기
-- 대상: 2026 겨울방학(term 1). 두 강좌 모두 금공반(G)이며, 명단 13명은 다른 강좌와 겹치는 수강이 없는 것을 확인했습니다.
-- 모두 교사 지정(assigned = true)으로 넣습니다.
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)
-- 이미 들어 있는 학생은 건너뜁니다 (여러 번 실행해도 중복되지 않음).

insert into as_enrollments (course_id, student_id, assigned)
select 36, e.student_id, true
  from as_enrollments e
 where e.course_id = 32
on conflict do nothing;

-- 확인: 두 강좌 인원이 같은지
select c.id, c.title, (select count(*) from as_enrollments e where e.course_id = c.id) as 인원
  from as_courses c where c.id in (32, 36);
