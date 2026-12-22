-- v28: 강좌 유형을 7개로 정리 (관리자)
-- 최종 유형 (표시 순서):
--   1 자격(월화)반  A   2 자격(목금)반  B   3 금공반  G   4 공무원반  GM
--   5 기초(목)반    KA  6 기초(금)반    KB  7 상경진반  S
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)
-- 주의: 2026 겨울방학의 '공무원반'(KEH) 강좌 1개는 GM(공무원반)으로 옮긴 뒤 KEH 유형을 지웁니다.
--       K(기초반, 사용 강좌 없음)도 지웁니다.

-- 1) 자격(목금)반 신규 추가 (코드 B)
insert into as_types (code, name, days, assign_only, sort, period, active)
values ('B', '자격(목금)반', '{4,5}'::int[], false, 2, '8·9교시 (16:40~18:30)', true)
on conflict (code) do update
  set name = excluded.name, days = excluded.days, assign_only = excluded.assign_only,
      sort = excluded.sort, period = excluded.period, active = true;

-- 2) 공무원반 중복 정리: KEH 강좌를 GM으로 옮기고 KEH 유형 삭제
update as_courses set type_code = 'GM' where type_code = 'KEH';
delete from as_type_dates where type_code in ('KEH', 'K');
delete from as_types where code in ('KEH', 'K')
  and not exists (select 1 from as_courses c where c.type_code = as_types.code);

-- 3) 나머지 7개 이름·요일·교사 지정 방식·기본 교시·순서 정리
update as_types set name = '자격(월화)반', days = '{1,2}'::int[], assign_only = false,
       period = '8·9교시 (16:40~18:30)', sort = 1, active = true where code = 'A';
update as_types set name = '금공반', days = '{1,2,3,4,5}'::int[], assign_only = true,
       period = '1·2교시 (08:40~10:30)', sort = 3, active = true where code = 'G';
update as_types set name = '공무원반', days = '{1,2,3,4,5}'::int[], assign_only = true,
       period = '1·2·3·4교시 (08:40~12:30)', sort = 4, active = true where code = 'GM';
update as_types set name = '기초(목)반', days = '{4}'::int[], assign_only = true,
       period = '8교시 (16:40~17:30)', sort = 5, active = true where code = 'KA';
update as_types set name = '기초(금)반', days = '{5}'::int[], assign_only = true,
       period = '8교시 (16:40~17:30)', sort = 6, active = true where code = 'KB';
update as_types set name = '상경진반', days = '{1,2,3,4,5}'::int[], assign_only = false,
       period = '', sort = 7, active = true where code = 'S';

-- 4) 위 7개 외의 유형은 숨김 (강좌가 남아 있으면 지우지 않고 숨김)
update as_types set active = false where code not in ('A', 'B', 'G', 'GM', 'KA', 'KB', 'S');

notify pgrst, 'reload schema';

-- 확인
select code, name, active, sort, days, assign_only, period from as_types order by sort;
