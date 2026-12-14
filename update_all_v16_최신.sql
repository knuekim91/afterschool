-- 강좌 유형 기본 설정 저장 함수 추가 (update_all_v16)
-- 강좌 유형 기본 설정 (관리자): 이름·기본 요일·기본 교시·신청 방식. 이미 개설된 강좌는 바뀌지 않음
create or replace function as_save_type(p_token uuid, p_code text, p_name text, p_days int[], p_period text, p_assign_only boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare a record;
begin
  select * into a from as_auth(p_token);
  if not a.o_super then raise exception '관리자만 사용할 수 있습니다.'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception '유형 이름을 입력해 주세요.'; end if;
  if p_days is null or cardinality(p_days) = 0 then raise exception '기본 요일을 하나 이상 고르세요.'; end if;
  update as_types set name = trim(p_name), days = p_days, period = coalesce(p_period, ''), assign_only = coalesce(p_assign_only, false)
   where code = p_code;
  if not found then raise exception '강좌 유형을 찾을 수 없습니다.'; end if;
end $$;

notify pgrst, 'reload schema';
