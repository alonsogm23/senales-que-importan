-- Enable only with SMTP, confirmed-email OTP and the production Worker configured.
alter table public.portal_profiles drop constraint portal_profiles_email_check;
alter table public.portal_profiles add constraint portal_profiles_email_check
  check (length(email) <= 254 and email ~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$');
alter table public.portal_patients drop constraint portal_patients_name_check;
alter table public.portal_patients add constraint portal_patients_name_check check (length(trim(name)) between 3 and 150);
alter table public.portal_patients alter column birth_date drop not null;

create table portal_private.patient_access_identities (
  account uuid primary key references public.portal_profiles(id),
  rut_digest text unique not null check (rut_digest ~ '^[a-f0-9]{64}$'),
  patient uuid unique not null references public.portal_patients(id)
);
alter table portal_private.patient_access_identities enable row level security;
revoke all on portal_private.patient_access_identities from public, anon, authenticated;

create table portal_private.professional_emails (
  email text primary key,
  role text not null check (role in ('doctor','personal','cenit','cenepsi','online')),
  name text not null
);
insert into portal_private.professional_emails(email,role,name) values
  ('dr.denisgomezconsultas@gmail.com','doctor','Dr. Gómez y secretaria personal'),
  ('consultacenepsi@gmail.com','cenepsi','Secretaría Cenepsi'),
  ('cenit@centrocenit.cl','cenit','Secretaría Cenit');
alter table portal_private.professional_emails enable row level security;
revoke all on portal_private.professional_emails from public, anon, authenticated;

-- Only the email verified by Supabase can select a predefined professional role.
create function portal_private.enroll_verified_email(full_name text, rut_hash text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  account_id uuid := auth.uid();
  email_address text;
  patient_id uuid;
  existing_identity portal_private.patient_access_identities;
  professional portal_private.professional_emails;
  profile public.portal_profiles;
begin
  select lower(u.email) into email_address from auth.users u
  join auth.sessions s on s.user_id=u.id
  where u.id=account_id and u.email_confirmed_at is not null
    and s.id=nullif(auth.jwt()->>'session_id','')::uuid
    and (s.not_after is null or s.not_after>now())
    and s.created_at>now()-interval '1 hour';
  if email_address is null then raise insufficient_privilege; end if;
  if length(trim(full_name)) not between 3 and 150 or rut_hash !~ '^[a-f0-9]{64}$'
    or full_name is null or rut_hash is null then raise invalid_parameter_value; end if;
  perform pg_advisory_xact_lock(hashtextextended(account_id::text,0));
  select * into professional from portal_private.professional_emails where email=email_address;
  select * into profile from public.portal_profiles where id=account_id;
  if found and (not profile.active or profile.email<>email_address) then raise insufficient_privilege; end if;
  if professional.email is not null then
    if profile.id is null then
      insert into public.portal_profiles(id,email,name,role) values(account_id,email_address,professional.name,professional.role);
    elsif profile.role<>professional.role then raise insufficient_privilege;
    end if;
    return portal_private.identity();
  end if;
  if profile.id is not null and profile.role<>'family' then raise insufficient_privilege; end if;
  select * into existing_identity from portal_private.patient_access_identities where account=account_id;
  if found then
    if existing_identity.rut_digest<>rut_hash then raise insufficient_privilege; end if;
    return portal_private.identity();
  end if;
  -- Existing patient history always requires an explicit administrative grant.
  -- A supplied name/RUT never searches for or attaches another patient's history.
  if profile.id is not null then raise insufficient_privilege; end if;
  insert into public.portal_profiles(id,email,name,role) values(account_id,email_address,trim(full_name),'family');
  insert into public.portal_patients(name,birth_date) values(trim(full_name),null) returning id into patient_id;
  insert into portal_private.patient_access_identities(account,rut_digest,patient) values(account_id,rut_hash,patient_id);
  insert into public.portal_grants(account,patient,manage,submit,clinical,evidence)
    values(account_id,patient_id,true,true,true,'Correo verificado. Espacio nuevo creado por el solicitante, sin vinculación automática a antecedentes anteriores.');
  perform portal_private.append_audit('account.enrolled',null);
  return portal_private.identity();
end
$$;
revoke all on function portal_private.enroll_verified_email(text,text) from public, anon;
grant execute on function portal_private.enroll_verified_email(text,text) to authenticated;
create function public.portal_enroll_verified_email(full_name text,rut_hash text)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select portal_private.enroll_verified_email(full_name,rut_hash)
$$;
revoke all on function public.portal_enroll_verified_email(text,text) from public, anon;
grant execute on function public.portal_enroll_verified_email(text,text) to authenticated;

-- Supabase Auth performs email verification; clients cannot write portal roles.
drop trigger portal_demo_auth_guard on auth.users;
notify pgrst, 'reload schema';
