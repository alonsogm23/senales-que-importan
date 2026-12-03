create or replace function portal_private.actor_role()
returns text language sql stable security definer set search_path='' as $$
 select p.role from public.portal_profiles p
 where p.id=portal_private.session_user()
 and (
   p.role='family'
   or (select auth.jwt())->>'aal'='aal2'
   or (
     p.email=lower((select auth.jwt())->>'email')
     and exists(select 1 from portal_private.professional_emails e where e.email=p.email and e.role=p.role)
     and exists(
       select 1 from jsonb_array_elements(
         case when jsonb_typeof((select auth.jwt())->'amr')='array'
           then (select auth.jwt())->'amr' else '[]'::jsonb end
       ) method
       where method->>'method'='otp'
         and (method->>'timestamp')::numeric>extract(epoch from now())-3600
         and (method->>'timestamp')::numeric<=extract(epoch from now())+60
     )
   )
 )
$$;