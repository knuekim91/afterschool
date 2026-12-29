-- v33: 담임 선생님 수강신청·수강취소 + 변경 기록 보강 + 강좌 개설 기간 정리
-- 실행: Supabase > SQL Editor 에서 이 파일 전체를 한 번 실행하세요. (여러 번 실행해도 괜찮고, 기존 데이터는 지워지지 않습니다)
-- 순서: 이 파일을 먼저 실행한 다음 index.html 을 올려 주세요.
begin;

-- 1) 변경 기록: 강좌가 나중에 삭제되어도 기록이 남아 보이도록 학기·강좌명을 함께 저장
alter table as_audit add column if not exists term_id      bigint;
alter table as_audit add column if not exists course_title text;
update as_audit u set term_id = c.term_id, course_title = c.title
  from as_courses c where c.id = u.course_id and u.term_id is null;
create index if not exists as_audit_term on as_audit (term_id, id desc);

create or replace function as_audit_add(p_role text, p_uid bigint, p_action text, p_course bigint, p_student bigint, p_detail text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  insert into as_audit (role, user_id, action, course_id, student_id, detail, term_id, course_title)
  values (p_role, p_uid, p_action, p_course, p_student, left(p_detail, 300),
          (select c.term_id from as_courses c where c.id = p_course), (select c.title from as_courses c where c.id = p_course));
end $$;
revoke execute on function as_audit_add(text, bigint, text, bigint, bigint, text) from public, anon, authenticated;

-- 2) 변경 기록 보기 (관리자·부관리자). p_kind: all 전체 / enroll 수강 변경 / hr 담임이 바꾼 것
drop function if exists as_get_audit(uuid, bigint, int);
create or replace function as_get_audit(p_token uuid, p_term bigint, p_limit int, p_kind text default 'all') returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a record;
begin
  select * into a from as_auth(p_token);
  if not a.o_admin then raise exception '관리자만 사용할 수 있습니다.'; end if;
  return (select coalesce(json_agg(x order by x.id desc), '[]'::json) from (
    select u.id, u.at, u.action, u.detail, coalesce(c.title, u.course_title || ' (삭제된 강좌)') as course,
           case u.role when 'teacher' then (select t.name || ' 선생님' from as_teachers t where t.id = u.user_id)
                       when 'student' then (select s.grade || '-' || s.class || ' ' || s.name from as_students s where s.id = u.user_id)
                       else '자동' end as who,
           (select s.grade || '-' || s.class || ' ' || s.number || '번 ' || s.name from as_students s where s.id = u.student_id) as student
      from as_audit u left join as_courses c on c.id = u.course_id
     where coalesce(c.term_id, u.term_id) = p_term
       and (coalesce(p_kind, 'all') = 'all'
            or (p_kind = 'hr'     and u.action in ('담임 수강신청', '담임 수강취소'))
            or (p_kind = 'enroll' and u.student_id is not null))
     order by u.id desc limit least(greatest(coalesce(p_limit, 200), 1), 1000)) x);
end $$;

-- 3) 내부: 이 학생의 담임인지 확인하고, 기록에 남길 '1-4 담임 홍길동' 을 돌려줌
create or replace function as_hr_check(p_token uuid, p_student bigint, out o_uid bigint, out o_label text)
language plpgsql security definer set search_path = public, extensions as $$
declare a record; st as_students%rowtype; te as_teachers%rowtype;
begin
  select * into a from as_auth(p_token);
  if a.o_role <> 'teacher' then raise exception '담임 선생님만 사용할 수 있습니다.'; end if;
  select * into st from as_students where id = p_student;
  if not found then raise exception '학생을 찾을 수 없습니다.'; end if;
  select * into te from as_teachers where id = a.o_uid;
  if te.hr_grade is distinct from st.grade or te.hr_class is distinct from st.class then
    raise exception '본인 반 학생만 신청·취소할 수 있습니다.';
  end if;
  o_uid := te.id;
  o_label := st.grade || '-' || st.class || ' 담임 ' || te.name;
end $$;
revoke all on function as_hr_check(uuid, bigint) from public, anon, authenticated;

-- 4) 담임 수강신청: '학생 수강신청 열기' 와 관계없이 가능. 폐강·신청 마감·정원·학년·시간 겹침은 그대로 지킴
create or replace function as_hr_enroll(p_token uuid, p_course bigint, p_student bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare h record; c as_courses%rowtype; n int;
begin
  select * into h from as_hr_check(p_token, p_student);
  select * into c from as_courses where id = p_course for update;
  if not found then raise exception '강좌를 찾을 수 없습니다.'; end if;
  if c.status = 'closed' then raise exception '신청이 마감된 강좌입니다. 관리자에게 문의해 주세요.'; end if;
  select count(*) into n from as_enrollments where course_id = p_course;
  if c.capacity is not null and n >= c.capacity
     and not exists (select 1 from as_enrollments where course_id = p_course and student_id = p_student) then
    raise exception '정원이 가득 찼습니다.';
  end if;
  perform as_do_enroll(p_student, p_course, false);
  perform as_audit_add('teacher', h.o_uid, '담임 수강신청', p_course, p_student, h.o_label);
end $$;

-- 5) 담임 수강취소: 입력된 출석이 있으면 함께 지워지며, 몇 건이었는지 기록에 남김
create or replace function as_hr_cancel(p_token uuid, p_course bigint, p_student bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare h record; n int;
begin
  select * into h from as_hr_check(p_token, p_student);
  delete from as_enrollments where course_id = p_course and student_id = p_student;
  if not found then raise exception '수강 중인 강좌가 아닙니다.'; end if;
  delete from as_attendance where course_id = p_course and student_id = p_student;
  get diagnostics n = row_count;
  perform as_audit_add('teacher', h.o_uid, '담임 수강취소', p_course, p_student,
                       h.o_label || case when n > 0 then ' · 출석 ' || n || '건 함께 삭제' else '' end);
  perform as_promote(p_course);
end $$;

-- 6) 강좌 삭제: 개설·수정이 막힌 기간에는 일반 교사가 삭제할 수 없음. 삭제도 변경 기록에 남김
create or replace function as_delete_course(p_token uuid, p_course bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare a record; c as_courses%rowtype;
begin
  select * into a from as_auth(p_token);
  select * into c from as_courses where id = p_course;
  if not found then raise exception '강좌를 찾을 수 없습니다.'; end if;
  if a.o_role <> 'teacher' or (not a.o_admin and c.teacher_id <> a.o_uid) then
    raise exception '본인이 개설한 강좌만 삭제할 수 있습니다.';
  end if;
  if not a.o_admin and not (select case when t.course_open_from is not null and t.course_open_to is not null
                                       then current_date between t.course_open_from and t.course_open_to
                                       else t.course_open end
                            from as_terms t where t.id = c.term_id) then
    raise exception '지금은 강좌 개설·수정 기간이 아니어서 삭제할 수 없습니다.';
  end if;
  if exists (select 1 from as_enrollments where course_id = p_course) then
    raise exception '수강생이 있는 강좌는 삭제할 수 없습니다. 먼저 폐강 처리하거나 수강생을 제외해 주세요.';
  end if;
  perform as_audit_add('teacher', a.o_uid, '강좌 삭제', p_course, null, null);
  delete from as_courses where id = p_course;
end $$;

-- 7) 강좌 개설 허용 기간의 '오늘' 을 한국 날짜로 판정 (기존에는 UTC 라 오전 9시 전에 하루 어긋남)
--    ※ 나중에 as_save_course 를 다시 만들면 이 두 줄도 다시 실행해야 합니다.
alter function as_save_course(uuid, json)     set timezone to 'Asia/Seoul';
alter function as_delete_course(uuid, bigint) set timezone to 'Asia/Seoul';

commit;
notify pgrst, 'reload schema';
