-- 팀티칭 강좌 + 강사별 수당 (update_all_v18)
-- 교시 시간 계산: '8·9교시 (…)' → 2, '8교시' → 1 (교시 글자 앞의 숫자 개수)
create or replace function as_pay_hours(p text) returns int
language sql immutable as $$
  select coalesce(nullif((select count(*) from regexp_matches(split_part(coalesce(p, ''), '교시', 1), '[0-9]+', 'g')), 0), 2)::int
$$;

create or replace function as_get_pay(p_token uuid, p_term bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a record; v_rate int; v_a json; v_b json;
begin
  select * into a from as_auth(p_token);
  if not a.o_admin then raise exception '관리자와 부관리자만 열람할 수 있습니다.'; end if;
  select pay_rate into v_rate from as_terms where id = p_term;
  -- 일반 강좌: 강좌 한 줄
  select coalesce(json_agg(json_build_object(
            'id', c.id, 'title', c.title, 'teacher', t.name, 'pay_account', c.pay_account, 'type_code', c.type_code,
            'grades_text', (select string_agg(g::text, ',' order by g) from unnest(c.grades) g),
            'grade_min', (select min(g) from unnest(c.grades) g),
            'period', c.period, 'lessons', z.lessons, 'hours', z.lessons * z.hpd, 'amount', z.lessons * z.hpd * coalesce(v_rate, 35000)
          ) order by (select min(g) from unnest(c.grades) g), c.title, c.id), '[]'::json)
    into v_a
    from as_courses c
    join as_teachers t on t.id = c.teacher_id
    cross join lateral (
      select coalesce(array_length(c.dates, 1), 0)
             - (select count(*) from as_class_changes k where k.course_id = c.id)
             + (select count(*) from as_class_changes k where k.course_id = c.id and k.new_date is not null) as lessons,
             case when c.type_code in ('KA','KB') then 1 else 2 end as hpd
    ) z
   where c.term_id = p_term and c.status <> 'cancelled'
     and not exists (select 1 from as_course_slots s where s.course_id = c.id);
  -- 팀티칭: 강사(과목)마다 한 줄. 강사별 요일에 맞는 수업 횟수와 교시 시간으로 계산
  select coalesce(json_agg(json_build_object(
            'id', c.id, 'title', c.title || ' · ' || s.subject, 'teacher', t.name, 'pay_account', s.pay_account, 'type_code', c.type_code,
            'grades_text', (select string_agg(g::text, ',' order by g) from unnest(c.grades) g),
            'grade_min', (select min(g) from unnest(c.grades) g),
            'period', s.period, 'lessons', z.lessons, 'hours', z.hours, 'amount', z.hours * coalesce(v_rate, 35000)
          ) order by (select min(g) from unnest(c.grades) g), c.title, c.id, s.seq), '[]'::json)
    into v_b
    from as_course_slots s
    join as_courses c on c.id = s.course_id
    join as_teachers t on t.id = s.teacher_id
    cross join lateral (
      select coalesce(sum(q.cnt), 0) as lessons,
             coalesce(sum(q.cnt * case when nullif(s.day_periods ->> q.d::text, '') is not null
                                       then as_pay_hours(s.day_periods ->> q.d::text)
                                       when (select count(*) from regexp_matches(split_part(coalesce(s.period, ''), '교시', 1), '[0-9]+', 'g')) = 1
                                       then 1  -- 교시가 하나만 적힌 경우(예: 3교시) 1시간
                                       else (case when c.type_code in ('KA','KB') then 1 else 2 end) end), 0) as hours
        from (
          select d,
                 (select count(*) from unnest(c.dates) x where extract(isodow from x)::int = d)
               - (select count(*) from as_class_changes k where k.course_id = c.id and extract(isodow from k.orig_date)::int = d)
               + (select count(*) from as_class_changes k where k.course_id = c.id and k.new_date is not null and extract(isodow from k.new_date)::int = d) as cnt
            from generate_series(1, 7) d
           where d = any(s.days)
        ) q
    ) z
   where c.term_id = p_term and c.status <> 'cancelled';
  return (v_a::jsonb || v_b::jsonb)::json;
end $$;

-- 팀티칭: 한 강좌에 강사 여러 명(과목·담당 교사·요일·교시를 강사마다 따로)
create table if not exists as_course_slots (
  id         bigint generated always as identity primary key,
  course_id  bigint not null references as_courses(id) on delete cascade,
  seq        int    not null,
  subject    text   not null,
  teacher_id bigint not null references as_teachers(id),
  days       int[]  not null,
  period     text   not null default '',
  unique (course_id, seq)
);
alter table as_course_slots enable row level security;
alter table as_course_slots add column if not exists day_periods jsonb;     -- 요일별 교시 {"1":"1·2교시", ...} (없으면 공통 교시)
alter table as_course_slots add column if not exists pay_account text not null default '';   -- 이 강사의 수당 입금 계좌

-- 강좌의 강사 구성 저장 (개설한 교사 또는 관리자). 빈 배열이면 일반강좌로 되돌림, 아니면 2~5명
create or replace function as_save_course_slots(p_token uuid, p_course bigint, p_slots json) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare a record; v_owner bigint; n int; x json;
begin
  select * into a from as_auth(p_token);
  if a.o_role <> 'teacher' then raise exception '교사만 사용할 수 있습니다.'; end if;
  select teacher_id into v_owner from as_courses where id = p_course;
  if not found then raise exception '강좌를 찾을 수 없습니다.'; end if;
  if not a.o_admin and v_owner <> a.o_uid then raise exception '본인이 개설한 강좌만 수정할 수 있습니다.'; end if;
  n := coalesce(json_array_length(p_slots), 0);
  if n = 1 or n > 5 then raise exception '팀티칭은 강사를 2명에서 5명까지 정할 수 있습니다.'; end if;
  delete from as_course_slots where course_id = p_course;
  for x in select * from json_array_elements(coalesce(p_slots, '[]'::json)) loop
    if coalesce(trim(x->>'subject'), '') = '' then raise exception '팀티칭 과목명을 입력해 주세요.'; end if;
    if not exists (select 1 from as_teachers where id = (x->>'teacher_id')::bigint) then raise exception '담당 교사를 골라 주세요.'; end if;
    if x->'days' is null or json_array_length(x->'days') = 0 then raise exception '팀티칭 요일을 골라 주세요.'; end if;
  end loop;
  insert into as_course_slots (course_id, seq, subject, teacher_id, days, period, day_periods, pay_account)
  select p_course, ord::int, trim(item->>'subject'), (item->>'teacher_id')::bigint,
         array(select (json_array_elements_text(item->'days'))::int)::int[], coalesce(item->>'period', ''),
         (item->'day_periods')::jsonb, coalesce(item->>'pay_account', '')
    from json_array_elements(coalesce(p_slots, '[]'::json)) with ordinality as t(item, ord);
end $$;

-- 학기 안 팀티칭 강좌의 강사 구성 조회 (로그인한 사용자)
create or replace function as_get_course_slots(p_token uuid, p_term bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v json;
begin
  perform * from as_auth(p_token);
  select coalesce(json_agg(json_build_object('course_id', s.course_id, 'seq', s.seq, 'subject', s.subject,
           'teacher_id', s.teacher_id, 'teacher_name', t.name, 'days', s.days, 'period', s.period,
           'day_periods', s.day_periods, 'pay_account', s.pay_account) order by s.course_id, s.seq), '[]'::json)
    into v
    from as_course_slots s join as_courses c on c.id = s.course_id join as_teachers t on t.id = s.teacher_id
   where c.term_id = p_term;
  return v;
end $$;

notify pgrst, 'reload schema';
