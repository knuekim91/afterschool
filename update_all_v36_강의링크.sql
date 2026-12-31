-- v36: 강좌별 '강의링크' (선생님이 강좌 개설·수정에서 입력, 학생 화면에서 버튼으로 열기)
-- 실행: Supabase > SQL Editor 에서 이 파일 전체를 한 번 실행하세요. (v35 다음. 여러 번 실행해도 괜찮습니다)
begin;
alter table as_courses add column if not exists link text not null default '';   -- 비어 있으면 버튼이 나오지 않음

do $do$
declare
  r record; d text; n int;
begin
  for r in select * from (values
    -- 강좌 저장: 링크 값이 함께 왔을 때만 바꿈(예전 화면에서 저장해도 링크가 지워지지 않음)
    ('as_save_course(uuid,json)', $a$  return v_id;$a$, $b$  if (p_course->>'link') is not null then
    if btrim(p_course->>'link') <> '' and btrim(p_course->>'link') !~* '^https?://[^[:space:]]+$' then
      raise exception '강의링크는 https:// 로 시작하는 주소로 입력해 주세요.';
    end if;
    update as_courses set link = btrim(p_course->>'link') where id = v_id;
  end if;
  return v_id;$b$, 1),
    ('as_get_state(uuid,bigint)', $a$'no_pay', c.no_pay,$a$, $b$'link', c.link, 'no_pay', c.no_pay,$b$, 1)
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
