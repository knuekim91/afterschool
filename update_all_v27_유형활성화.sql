-- v27: 강좌 유형 다시 켜기 (관리자)
-- 원인: as_types의 active 값이 모든 유형에서 false 여서, 새 강좌 개설 화면에 유형이 나오지 않고 자격A만 보였음.
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)
--
-- 아래 코드만 켭니다.  G = 금공반, KEH = 공무원반 (2026 겨울방학에서 사용 중), A = 자격A (기본 유형)
-- 다른 유형(GM 공무원반 중복, KA·KB 기초A·B, K, S)은 그대로 꺼 둡니다. 필요하면 코드를 추가하세요.

update as_types set active = true where code in ('A', 'G', 'KEH');

-- 확인
select code, name, active, sort from as_types order by sort;
