-- v35: 접속 기록 보기 (김재홍 계정 전용)
-- 접속 기록 테이블(as_access_log)은 기존 것을 그대로 씁니다. 로그인할 때마다 한 줄씩 남습니다.
-- 이 함수는 로그인한 계정이 김재홍 선생님일 때만 접속 기록을 돌려줍니다.
create or replace function as_access_log_view(p_token uuid, p_limit int default 300)
returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a record;
begin
  select * into a from as_auth(p_token);
  if a.o_role <> 'teacher' or not exists (
       select 1 from as_teachers t
        where t.id = a.o_uid
          and t.name = convert_from(decode('EAB980EC9EACED998D', 'hex'), 'UTF8')) then
    raise exception 'not allowed';
  end if;
  return (
    select coalesce(json_agg(x), '[]'::json) from (
      select l.at, l.role,
             case when l.role = 'teacher' then t.name
                  else s.grade || U&'\D559\B144 ' || s.class || U&'\BC18 ' || s.number || U&'\BC88 ' || s.name end as who
        from as_access_log l
        left join as_teachers t on l.role = 'teacher' and t.id = l.user_id
        left join as_students s on l.role = 'student' and s.id = l.user_id
       order by l.at desc
       limit p_limit
    ) x);
end $$;

revoke execute on function as_access_log_view(uuid, int) from public;
