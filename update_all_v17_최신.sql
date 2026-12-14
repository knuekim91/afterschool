-- 강좌 유형 추가 함수 (update_all_v17)
-- 강좌 유형 추가 (관리자): 새 코드로 유형을 만듭니다. 기존 유형은 바뀌지 않음
create or replace function as_add_type(p_token uuid, p_code text, p_name text, p_days int[], p_period text, p_assign_only boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare a record; v_sort int;
begin
  select * into a from as_auth(p_token);
  if not a.o_super then raise exception '관리자만 사용할 수 있습니다.'; end if;
  if coalesce(trim(p_code), '') !~ '^[A-Z0-9_]{1,10}$' then raise exception '유형 코드는 영문·숫자 10자 이하여야 합니다.'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception '유형 이름을 입력해 주세요.'; end if;
  if p_days is null or cardinality(p_days) = 0 then raise exception '기본 요일을 하나 이상 고르세요.'; end if;
  if exists (select 1 from as_types where code = p_code) then raise exception '이미 있는 유형 코드입니다.'; end if;
  select coalesce(max(sort), 0) + 1 into v_sort from as_types;
  insert into as_types (code, name, days, assign_only, sort, period, active)
  values (p_code, trim(p_name), p_days, coalesce(p_assign_only, false), v_sort, coalesce(p_period, ''), true);
end $$;

notify pgrst, 'reload schema';
