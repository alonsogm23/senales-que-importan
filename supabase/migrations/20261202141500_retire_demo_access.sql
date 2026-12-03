-- Retain historical demo records while excluding them from operational inboxes.
alter table public.portal_requests add column archived boolean not null default false;
update public.portal_requests r set archived=true
from public.portal_profiles p where p.id=r.requester and p.email like '%@example.invalid';
update public.portal_profiles set active=false where email like '%@example.invalid';

create or replace function portal_private.can_request(rid uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.portal_requests r where r.id=rid and not r.archived and case portal_private.actor_role()
 when 'doctor' then true when 'personal' then true when 'cenit' then r.center='CENIT' when 'cenepsi' then r.center='Cenepsi' when 'online' then r.center='Online'
 when 'family' then portal_private.has_grant(r.patient,portal_private.actor(),'manage')
 or (r.requester=portal_private.actor() and portal_private.has_grant(r.patient,portal_private.actor(),'submit'))
 or (portal_private.has_grant(r.patient,portal_private.actor(),'clinical') and
 (exists(select 1 from public.portal_message_recipients mr join public.portal_messages m on m.id=mr.message where m.request=r.id and mr.account=portal_private.actor())
 or exists(select 1 from public.portal_document_recipients dr join public.portal_documents d on d.id=dr.document where d.request=r.id and d.approved_by is not null and dr.account=portal_private.actor())))
 else false end)
$$;
