-- v29: 수강생 배정 시 '요일 겹침' 조건을 '요일 + 교시 겹침'으로 수정
-- 예: 금공반 김태성(1·2교시) 수강 중인 학생을 금공반 안대병(3·4교시)에 배정 → 허용
--     같은 요일이라도 교시가 겹치지 않으면 막지 않습니다.
-- 교시를 알 수 없는 강좌(교시가 비어 있음)는 기존처럼 겹치는 것으로 봅니다.
-- 실행: Supabase SQL Editor에서 이 파일 전체를 한 번 실행하세요. (직접 실행은 선생님이 하십시오)

-- 1) '1·2교시 (08:40~10:30)' 같은 문자열에서 교시 번호만 뽑기 → {1,2}
create or replace function as_period_nums(p text) returns int[]
language sql immutable as $$
  select coalesce(array(select (m[1])::int from regexp_matches(split_part(coalesce(p, ''), '교시', 1), '([0-9]+)', 'g') m), '{}'::int[])
$$;

-- 2) 강좌의 특정 요일 교시: 요일별 교시가 있으면 그것, 없으면 강좌 공통 교시
create or replace function as_wk_periods(c as_courses, w int) returns int[]
language sql stable as $$
  select as_period_nums(coalesce(nullif(c.day_periods ->> w::text, ''), c.period))
$$;

-- 3) 두 강좌가 같은 요일에 교시까지 겹치는지
create or replace function as_courses_clash(c1 as_courses, d1 int[], c2 as_courses, d2 int[]) returns boolean
language plpgsql stable as $$
declare w int; p1 int[]; p2 int[];
begin
  foreach w in array coalesce(d1, '{}'::int[]) loop
    if w = any(coalesce(d2, '{}'::int[])) then
      p1 := as_wk_periods(c1, w);
      p2 := as_wk_periods(c2, w);
      if cardinality(p1) = 0 or cardinality(p2) = 0 then return true; end if;   -- 교시 불명 → 겹침으로 봄
      if p1 && p2 then return true; end if;                                    -- 교시가 하나라도 같으면 겹침
    end if;
  end loop;
  return false;
end $$;

-- 4) 수강 배정 (v29: 요일이 같아도 교시가 다르면 허용)
create or replace function as_do_enroll(p_student bigint, p_course bigint, p_self boolean)
returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  c  as_courses%rowtype;
  c2r as_courses%rowtype;
  ty as_types%rowtype;
  st as_students%rowtype;
  s  as_terms%rowtype;
  o  record;
  n  int;
  other text;
begin
  select * into c from as_courses where id = p_course for update;
  if not found then raise exception '강좌를 찾을 수 없습니다.'; end if;
  select * into ty from as_types where code = c.type_code;
  select * into st from as_students where id = p_student;
  if not found then raise exception '학생을 찾을 수 없습니다.'; end if;
  select * into s from as_terms where id = c.term_id;

  if c.status = 'cancelled' then raise exception '폐강된 강좌입니다.'; end if;
  if not (st.grade = any (c.grades)) then raise exception '수강 대상 학년이 아닙니다.'; end if;
  if exists (select 1 from as_enrollments where course_id = p_course and student_id = p_student) then
    raise exception '이미 신청한 강좌입니다.';
  end if;

  -- 같은 학기 다른 강좌와 요일·교시가 겹치는지 (v29)
  for o in
    select c2.id as cid, coalesce(c2.days, t2.days) as d2
      from as_enrollments e
      join as_courses c2 on c2.id = e.course_id
      join as_types   t2 on t2.code = c2.type_code
     where e.student_id = p_student and c2.term_id = c.term_id
       and c2.status <> 'cancelled'
  loop
    select * into c2r from as_courses where id = o.cid;
    if as_courses_clash(c, coalesce(c.days, ty.days), c2r, o.d2) then
      select title into other from as_courses where id = o.cid;
      raise exception '요일·교시가 겹치는 강좌(%)를 이미 수강 중입니다.', other;
    end if;
  end loop;

  if ty.solo_group is not null then
    select c2.title into other
      from as_enrollments e
      join as_courses c2 on c2.id = e.course_id
      join as_types   t2 on t2.code = c2.type_code
     where e.student_id = p_student and c2.term_id = c.term_id
       and c2.status <> 'cancelled' and t2.solo_group = ty.solo_group
     limit 1;
    if other is not null then
      raise exception '%반은 한 강좌만 수강할 수 있습니다. (이미 수강 중: %)', ty.solo_group, other;
    end if;
  end if;

  if p_self then
    if not s.enroll_open then raise exception '지금은 수강신청 기간이 아닙니다.'; end if;
    if ty.assign_only then raise exception '이 강좌는 선생님이 학생을 지정하는 강좌입니다.'; end if;
    if c.status <> 'open' then raise exception '신청이 마감된 강좌입니다.'; end if;
    select count(*) into n from as_enrollments where course_id = p_course;
    if c.capacity is not null and n >= c.capacity then raise exception '정원이 가득 찼습니다.'; end if;
  end if;

  insert into as_enrollments (course_id, student_id, assigned) values (p_course, p_student, not p_self);
  delete from as_waitlist where course_id = p_course and student_id = p_student;
end $$;

notify pgrst, 'reload schema';
