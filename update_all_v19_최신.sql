-- 날짜별 교시 (update_all_v19)
-- v19: 날짜별 교시 (2주 이상 운영 시 주차마다 다른 교시)
alter table as_course_slots add column if not exists date_periods jsonb;   -- {"2027-01-11":"1·2교시 (08:40~10:30)", ...}

-- 한 수업 날짜의 시간(교시 수 기준). 날짜별 지정 > 요일별 교시 > 공통 교시(한 교시면 1시간) > 유형 규칙
create or replace function as_slot_hr(s as_course_slots, c as_courses, d date) returns int
language sql stable as $$
  select case
    when nullif(s.date_periods ->> d::text, '') is not null then as_pay_hours(s.date_periods ->> d::text)
    when nullif(s.day_periods ->> extract(isodow from d)::int::text, '') is not null then as_pay_hours(s.day_periods ->> extract(isodow from d)::int::text)
    when (select count(*) from regexp_matches(split_part(coalesce(s.period, ''), '교시', 1), '[0-9]+', 'g')) = 1 then 1
    else (case when c.type_code in ('KA','KB') then 1 else 2 end) end
$$;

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
  insert into as_course_slots (course_id, seq, subject, teacher_id, days, period, day_periods, date_periods, pay_account)
  select p_course, ord::int, trim(item->>'subject'), (item->>'teacher_id')::bigint,
         array(select (json_array_elements_text(item->'days'))::int)::int[], coalesce(item->>'period', ''),
         (item->'day_periods')::jsonb, (item->'date_periods')::jsonb, coalesce(item->>'pay_account', '')
    from json_array_elements(coalesce(p_slots, '[]'::json)) with ordinality as t(item, ord);
end $$;

create or replace function as_get_course_slots(p_token uuid, p_term bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v json;
begin
  perform * from as_auth(p_token);
  select coalesce(json_agg(json_build_object('course_id', s.course_id, 'seq', s.seq, 'subject', s.subject,
           'teacher_id', s.teacher_id, 'teacher_name', t.name, 'days', s.days, 'period', s.period,
           'day_periods', s.day_periods, 'date_periods', s.date_periods, 'pay_account', s.pay_account) order by s.course_id, s.seq), '[]'::json)
    into v
    from as_course_slots s join as_courses c on c.id = s.course_id join as_teachers t on t.id = s.teacher_id
   where c.term_id = p_term;
  return v;
end $$;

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
  -- 팀티칭: 강사(과목)마다 한 줄. 날짜별로 교시를 계산(날짜별 지정 > 요일별 > 공통 교시)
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
      select (select count(*) from unnest(c.dates) x where extract(isodow from x)::int = any(s.days))
           - (select count(*) from as_class_changes k where k.course_id = c.id and extract(isodow from k.orig_date)::int = any(s.days))
           + (select count(*) from as_class_changes k where k.course_id = c.id and k.new_date is not null and extract(isodow from k.new_date)::int = any(s.days)) as lessons,
             (select coalesce(sum(as_slot_hr(s, c, x)), 0) from unnest(c.dates) x where extract(isodow from x)::int = any(s.days))
           - (select coalesce(sum(as_slot_hr(s, c, k.orig_date)), 0) from as_class_changes k where k.course_id = c.id and extract(isodow from k.orig_date)::int = any(s.days))
           + (select coalesce(sum(as_slot_hr(s, c, k.new_date)), 0) from as_class_changes k where k.course_id = c.id and k.new_date is not null and extract(isodow from k.new_date)::int = any(s.days)) as hours
    ) z
   where c.term_id = p_term and c.status <> 'cancelled';
  return (v_a::jsonb || v_b::jsonb)::json;
end $$;

notify pgrst, 'reload schema';
