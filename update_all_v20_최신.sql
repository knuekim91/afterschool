-- 교시별 시간 기준표 추가 (v20). 여러 번 실행해도 안전합니다.

-- v20: 교시별 시간 기준표 (일정·설정 > 교시별 시간 기준표 > 확정). 예: {"1":"08:40~09:25","2":"09:35~10:20"}
alter table as_terms add column if not exists period_times json;

create or replace function as_save_period_times(p_token uuid, p_term bigint, p_times json) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare a record; k text; v text; out json := '{}'::json;
begin
  select * into a from as_auth(p_token);
  if not a.o_super then raise exception '관리자만 사용할 수 있습니다.'; end if;
  if not exists (select 1 from as_terms where id = p_term) then raise exception '방과후학교를 찾을 수 없습니다.'; end if;
  for k, v in select key, value from json_each_text(coalesce(p_times, '{}'::json)) loop
    if k !~ '^[1-9]$' then raise exception '교시 번호가 올바르지 않습니다: %', k; end if;
    if v is null or v = '' then continue; end if;
    if v !~ '^[0-2][0-9]:[0-5][0-9]~[0-2][0-9]:[0-5][0-9]$' then raise exception '%교시: 시간 형식이 올바르지 않습니다.', k; end if;
    if substr(v, 1, 5) >= substr(v, 7, 5) then raise exception '%교시: 끝 시간이 시작 시간보다 늦어야 합니다.', k; end if;
    out := (out::jsonb || jsonb_build_object(k, v))::json;
  end loop;
  update as_terms set period_times = out where id = p_term;
end $$;

notify pgrst, 'reload schema';
