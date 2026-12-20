-- v25: 강좌 유형 삭제 (관리자)
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)
--
-- 동작
--  · 그 유형으로 개설된 강좌가 하나도 없으면: 유형과 그 유형의 수업 날짜 설정을 완전히 삭제합니다.
--  · 강좌가 하나라도 있으면: 삭제하지 않고 '숨김'(active=false) 처리합니다.
--    숨김 유형은 새 강좌 개설 목록에서만 빠지고, 이미 개설된 강좌와 기록은 그대로 남습니다.
--  · 반환값: 'deleted' 또는 'hidden' (화면 안내 문구에 사용)

create or replace function as_delete_type(p_token uuid, p_code text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare a record; n int;
begin
  select * into a from as_auth(p_token);
  if not a.o_super then raise exception '관리자만 사용할 수 있습니다.'; end if;
  if not exists (select 1 from as_types where code = p_code) then raise exception '강좌 유형을 찾을 수 없습니다.'; end if;

  select count(*) into n from as_courses where type_code = p_code;
  if n > 0 then
    update as_types set active = false where code = p_code;
    return 'hidden';
  end if;

  delete from as_type_dates where type_code = p_code;
  delete from as_types where code = p_code;
  return 'deleted';
end $$;

notify pgrst, 'reload schema';

-- 확인 방법 (선택)
--   select code, name, active from as_types order by sort;
