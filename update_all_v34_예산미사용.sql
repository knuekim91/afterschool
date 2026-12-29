-- v34: '방과후부 예산 미사용' 강좌 (다른 부서 운영) — 수당 지급표에서 제외
-- 실행: Supabase > SQL Editor 에서 이 파일 전체를 한 번 실행하세요. (v33 다음. 여러 번 실행해도 괜찮습니다)
begin;
alter table as_courses add column if not exists no_pay boolean not null default false;   -- true: 다른 부서 예산으로 운영 → 수당 지급 대상 아님

-- 지금 쓰는 함수에 필요한 줄만 끼워 넣습니다. 바꿀 곳을 정확히 찾지 못하면 전체를 취소합니다.
do $do$
declare
  r record; d text; n int;
begin
  for r in select * from (values
    -- 강좌 저장: 예산 미사용이면 계좌번호 없이도 저장, 값이 바뀌면 변경 기록에 남김
    ('as_save_course(uuid,json)', $a$if v_pay = '' then raise$a$, $b$if v_pay = '' and not coalesce((p_course->>'no_pay')::boolean, false) then raise$b$, 1),
    ('as_save_course(uuid,json)', $a$  return v_id;$a$, $b$  if (p_course->>'no_pay') is not null then
    update as_courses set no_pay = (p_course->>'no_pay')::boolean where id = v_id and no_pay <> (p_course->>'no_pay')::boolean;
    if found then
      perform as_audit_add('teacher', a.o_uid, case when (p_course->>'no_pay')::boolean then '방과후부 예산 미사용으로 변경' else '방과후부 예산 사용으로 변경' end, v_id, null, null);
    end if;
  end if;
  return v_id;$b$, 1),
    ('as_get_state(uuid,bigint)', $a$'hours', c.hours,$a$, $b$'no_pay', c.no_pay, 'hours', c.hours,$b$, 1),
    ('as_get_pay(uuid,bigint)', $a$c.term_id = p_term and c.status <> 'cancelled'$a$, $b$c.term_id = p_term and not c.no_pay and c.status <> 'cancelled'$b$, 2),
    ('as_copy_courses(uuid,bigint,bigint,integer)', $a$hours, contents, status)$a$, $b$hours, contents, no_pay, status)$b$, 1),
    ('as_copy_courses(uuid,bigint,bigint,integer)', $a$c.hours, v_contents, 'open')$a$, $b$c.hours, v_contents, c.no_pay, 'open')$b$, 1)
  ) v(fn, old, new, cnt) loop
    d := pg_get_functiondef(r.fn::regprocedure);
    continue when position(r.new in d) > 0;                          -- 이미 적용됨
    n := (length(d) - length(replace(d, r.old, ''))) / length(r.old);
    if n <> r.cnt then raise exception '% 에서 바꿀 곳을 찾지 못했습니다 (%곳)', r.fn, n; end if;
    execute replace(d, r.old, r.new);
  end loop;
end $do$;
commit;
notify pgrst, 'reload schema';
