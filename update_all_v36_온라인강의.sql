-- v36: 강의계획서 '온라인 강의' 칸 (수업 목표 아래, 선택 입력)
-- 여러 번 실행해도 괜찮습니다. 지금 쓰는 함수에서 필요한 부분만 바꿉니다.
alter table as_courses add column if not exists online text not null default '';

do $mig$
declare d text; n text;
begin
  -- 1) 강좌 저장: online 값을 보낸 경우에만 바꿉니다 (예전 화면에서 저장해도 지워지지 않음)
  d := pg_get_functiondef('as_save_course(uuid,json)'::regprocedure);
  if position('''online''' in d) = 0 then
    n := replace(d, '  return v_id;',
      '  if (p_course->>''online'') is not null then' || chr(10) ||
      '    update as_courses set online = btrim(p_course->>''online'') where id = v_id;' || chr(10) ||
      '  end if;' || chr(10) ||
      '  return v_id;');
    if n = d then raise exception 'as_save_course: 바꿀 위치를 찾지 못했습니다.'; end if;
    execute n;
  end if;
  -- 2) 화면 데이터에 포함
  d := pg_get_functiondef('as_get_state(uuid,bigint)'::regprocedure);
  if position('''online''' in d) = 0 then
    n := replace(d, '''goals'', c.goals,', '''goals'', c.goals, ''online'', c.online,');
    if n = d then raise exception 'as_get_state: 바꿀 위치를 찾지 못했습니다.'; end if;
    execute n;
  end if;
  -- 3) 지난 학기 강좌 복사
  d := pg_get_functiondef('as_copy_courses(uuid,bigint,bigint,integer)'::regprocedure);
  if position('c.online' in d) = 0 then
    n := replace(replace(d, 'textbook, goals, hours', 'textbook, goals, online, hours'), 'c.goals, c.hours', 'c.goals, c.online, c.hours');
    if position('goals, online, hours' in n) = 0 or position('c.goals, c.online, c.hours' in n) = 0 then raise exception 'as_copy_courses: 바꿀 위치를 찾지 못했습니다.'; end if;
    execute n;
  end if;
end $mig$;
