-- Run once in Supabase > SQL Editor
create table clinics(id uuid primary key default gen_random_uuid(), slug text unique not null,
 name text not null, address text default '', phone text default '', logo_url text default '',
 reg_open boolean default true, start_no int default 101 check(start_no>0),
 opens time default '09:00', closes time default '21:00', days int[] default '{1,2,3,4,5,6}',
 notify boolean default true);
create table staff(user_id uuid references auth.users on delete cascade, clinic_id uuid references clinics on delete cascade,
 role text not null default 'reception' check(role in('admin','reception')), primary key(user_id,clinic_id));
create table doctors(id uuid primary key default gen_random_uuid(), clinic_id uuid not null references clinics on delete cascade,
 name text not null, mins int not null default 10 check(mins between 1 and 120),
 status text not null default 'available' check(status in('available','arriving','delayed','break','unavailable')),
 eta timestamptz);
create table tokens(id uuid primary key default gen_random_uuid(), clinic_id uuid not null references clinics,
 doctor_id uuid not null references doctors, day date not null, no int not null,
 name text not null, phone text not null, consent boolean not null default false,
 status text not null default 'waiting' check(status in('waiting','consulting','served','skipped','cancelled')),
 secret uuid unique not null default gen_random_uuid(), created_at timestamptz default now(), called_at timestamptz,
 unique(doctor_id,day,no));
create unique index one_active on tokens(doctor_id,day,phone,lower(name)) where status in('waiting','consulting','skipped');
create table outbox(id bigint generated always as identity primary key, token_id uuid references tokens on delete cascade,
 kind text not null, params jsonb not null, status text default 'pending', attempts int default 0,
 error text, created_at timestamptz default now(), updated_at timestamptz default now(), unique(token_id,kind));

create function is_staff(c uuid, admin boolean default false) returns boolean language sql stable security definer set search_path=public as
$$ select exists(select 1 from staff where user_id=auth.uid() and clinic_id=c and (not admin or role='admin')) $$;

alter table clinics enable row level security; alter table staff enable row level security;
alter table doctors enable row level security; alter table tokens enable row level security;
alter table outbox enable row level security;
create policy r on clinics for select using(is_staff(id));
create policy u on clinics for update using(is_staff(id,true));
create policy r on staff for select using(user_id=auth.uid());
create policy r on doctors for select using(is_staff(clinic_id));
create policy i on doctors for insert with check(is_staff(clinic_id,true));
create policy u on doctors for update using(is_staff(clinic_id)) with check(is_staff(clinic_id));
create policy r on tokens for select using(is_staff(clinic_id)); -- writes only via functions
create policy r on outbox for select using(exists(select 1 from tokens t where t.id=token_id and is_staff(t.clinic_id)));

create function today() returns date language sql stable as $$ select (now() at time zone 'Asia/Kolkata')::date $$;

create function ahead_of(t tokens) returns int language sql stable security definer set search_path=public as
$$ select count(*)::int from tokens x where x.doctor_id=t.doctor_id and x.day=t.day
   and (x.status='consulting' or (x.status='waiting' and x.no<t.no)) $$;

-- null means "cannot estimate honestly"
create function wait_of(d doctors, ahead int) returns int language sql stable as
$$ select case when d.status='available' then ahead*d.mins
   when d.status<>'unavailable' and d.eta>now() then ahead*d.mins+ceil(extract(epoch from d.eta-now())/60)::int end $$;

create function refresh(did uuid) returns void language plpgsql security definer set search_path=public as $$
declare d doctors; c clinics; t tokens; a int; w int; p jsonb; begin
 select * into d from doctors where id=did; select * into c from clinics where id=d.clinic_id;
 if c.notify then
  for t in select * from tokens where doctor_id=did and day=today() and consent and status in('waiting','consulting') loop
   a:=ahead_of(t); w:=wait_of(d,a);
   p:=jsonb_build_object('name',t.name,'clinic',c.name,'token',t.no,'ahead',a,'wait',w,'secret',t.secret);
   insert into outbox(token_id,kind,params) select t.id,k,p from (values
    ('registered',t.status='waiting'),
    ('three_ahead',t.status='waiting' and a=3),
    ('twenty_min',t.status='waiting' and w between 1 and 20),
    ('delay:'||coalesce(extract(epoch from d.eta)::bigint,0), t.status='waiting' and d.status='delayed'),
    ('turn:'||coalesce(extract(epoch from t.called_at)::bigint,0), t.status='consulting')
   ) v(k,yes) where yes on conflict do nothing;
  end loop;
 end if;
 perform realtime.send('{}'::jsonb,'changed','doc:'||did,false); -- carries no patient data
end $$;

create function doctor_changed() returns trigger language plpgsql security definer set search_path=public as
$$ begin perform refresh(new.id); return new; end $$;
create trigger doc_change after update on doctors for each row execute function doctor_changed();

create function register(p_slug text,p_doctor uuid,p_name text,p_phone text,p_consent boolean) returns uuid
language plpgsql security definer set search_path=public as $$
declare c clinics; n int; s uuid; local timestamp:=now() at time zone 'Asia/Kolkata'; begin
 select * into c from clinics where slug=p_slug;
 if c.id is null or not exists(select 1 from doctors where id=p_doctor and clinic_id=c.id) then raise 'Clinic or doctor not found'; end if;
 if not is_staff(c.id) then
  if not c.reg_open or not extract(dow from local)::int=any(c.days) or local::time not between c.opens and c.closes
   then raise 'Registration is closed. Please contact the clinic.'; end if;
  if (select count(*) from tokens where clinic_id=c.id and day=today() and phone=p_phone)>=4
   then raise 'Daily limit reached for this number. Please ask reception.'; end if;
 end if;
 if length(trim(p_name)) not between 2 and 60 or p_phone !~ '^[6-9][0-9]{9}$' then raise 'Enter a valid name and 10-digit mobile number'; end if;
 perform pg_advisory_xact_lock(hashtext(p_doctor::text));
 select coalesce(max(no)+1,c.start_no) into n from tokens where doctor_id=p_doctor and day=today();
 insert into tokens(clinic_id,doctor_id,day,no,name,phone,consent) values(c.id,p_doctor,today(),n,trim(p_name),p_phone,p_consent) returning secret into s;
 perform refresh(p_doctor); return s;
exception when unique_violation then raise 'This patient already has an active token today. Use your tracking link or ask reception.';
end $$;

create function clinic_public(p_slug text) returns json language sql stable security definer set search_path=public as
$$ select json_build_object('name',c.name,'address',address,'phone',phone,'logo',logo_url,'open',reg_open,
 'doctors',(select json_agg(json_build_object('id',id,'name',name,'status',status,'eta',eta) order by name) from doctors where clinic_id=c.id))
 from clinics c where slug=p_slug $$;

create function track(p_secret uuid) returns json language sql stable security definer set search_path=public as
$$ select json_build_object('clinic',c.name,'logo',c.logo_url,'phone',c.phone,'name',t.name,'no',t.no,'status',t.status,
 'doctor',d.name,'doctor_id',d.id,'dstatus',d.status,'eta',d.eta,'ahead',ahead_of(t),'wait',wait_of(d,ahead_of(t)),
 'current',(select no from tokens where doctor_id=d.id and day=t.day and status='consulting'),'expired',t.day<today())
 from tokens t join doctors d on d.id=t.doctor_id join clinics c on c.id=t.clinic_id where t.secret=p_secret $$;

create function cancel_mine(p_secret uuid) returns void language plpgsql security definer set search_path=public as $$
declare d uuid; begin
 update tokens set status='cancelled' where secret=p_secret and day=today() and status in('waiting','skipped') returning doctor_id into d;
 if d is null then raise 'This token can no longer be cancelled'; end if; perform refresh(d); end $$;

create function set_status(p_id uuid,p_status text) returns void language plpgsql security definer set search_path=public as $$
declare t tokens; begin
 select * into t from tokens where id=p_id and day=today();
 if t.id is null or not is_staff(t.clinic_id) then raise 'Not allowed'; end if;
 perform pg_advisory_xact_lock(hashtext(t.doctor_id::text));
 update tokens set status=p_status where id=p_id; perform refresh(t.doctor_id); end $$;

create function call_next(p_doctor uuid) returns void language plpgsql security definer set search_path=public as $$
declare c uuid; nxt uuid; begin
 select clinic_id into c from doctors where id=p_doctor;
 if not coalesce(is_staff(c),false) then raise 'Not allowed'; end if;
 perform pg_advisory_xact_lock(hashtext(p_doctor::text));
 if (select status from doctors where id=p_doctor)<>'available' then raise 'Set the doctor to Available first'; end if;
 select id into nxt from tokens where doctor_id=p_doctor and day=today() and status='waiting' order by no limit 1;
 update tokens set status='served' where doctor_id=p_doctor and day=today() and status='consulting';
 update tokens set status='consulting',called_at=now() where id=nxt;
 perform refresh(p_doctor); end $$;

create function claim_messages() returns table(id bigint,kind text,params jsonb,phone text,attempts int)
language sql security definer set search_path=public as $$
 update outbox o set status='sending',attempts=o.attempts+1,updated_at=now() from tokens t
 where t.id=o.token_id and o.id in(select q.id from outbox q where q.attempts<3 and q.created_at>now()-interval '1 hour'
  and (q.status in('pending','failed') or (q.status='sending' and q.updated_at<now()-interval '5 minutes'))
  order by q.id limit 20 for update skip locked)
 returning o.id,o.kind,o.params,t.phone,o.attempts $$;

revoke execute on function refresh(uuid), claim_messages(), ahead_of(tokens) from public, anon, authenticated;
grant execute on function claim_messages() to service_role;

-- YOUR FIRST CLINIC (edit these)
insert into clinics(slug,name) values('demo','Demo Clinic');
insert into doctors(clinic_id,name) select id,'Dr. Demo' from clinics where slug='demo';
-- After adding the login in Authentication > Users:
-- insert into staff select u.id,c.id,'admin' from auth.users u, clinics c where u.email='YOU@example.com' and c.slug='demo';
