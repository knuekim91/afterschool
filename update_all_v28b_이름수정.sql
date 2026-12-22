-- v28b: 유형 이름만 다시 설정 (한글 깨짐 방지를 위해 유니코드 이스케이프 사용)
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)

update as_types set name = U&'\C790\ACA9(\C6D4\D654)\BC18' where code = 'A';
update as_types set name = U&'\C790\ACA9(\BAA9\AE08)\BC18' where code = 'B';
update as_types set name = U&'\AE08\ACF5\BC18' where code = 'G';
update as_types set name = U&'\ACF5\BB34\C6D0\BC18' where code = 'GM';
update as_types set name = U&'\AE30\CD08(\BAA9)\BC18' where code = 'KA';
update as_types set name = U&'\AE30\CD08(\AE08)\BC18' where code = 'KB';
update as_types set name = U&'\C0C1\ACBD\C9C4\BC18' where code = 'S';

-- 확인
select code, name, active, sort from as_types order by sort;
