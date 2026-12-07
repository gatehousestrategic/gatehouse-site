-- Portal v5: an item can be limited to some of the client's codes.
-- code_ids empty (null) = every code of the client sees it, as before.
-- Run after portal-v4.sql and portal-client-emails.sql. Safe to run again.

alter table portal_items add column if not exists code_ids uuid[];

-- Same as v4, plus the code check on items.
create or replace function portal_open(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare
  s portal_sessions%rowtype;
  v_name text;
begin
  select * into s from portal_sessions where token = p_token and expires_at > now();
  if not found then
    return json_build_object('ok', false, 'error', 'expired');
  end if;
  select name into v_name from portal_clients where id = s.client_id and not archived;
  if v_name is null then
    return json_build_object('ok', false, 'error', 'expired');
  end if;
  insert into portal_events (kind, client_id, code_id, ip, user_agent, admin)
  values ('portal_view', s.client_id, s.code_id, portal_req('ip'), portal_req('ua'), s.admin);
  if not s.admin then
    update portal_messages set read_at = now() where client_id = s.client_id and from_admin and read_at is null;
  end if;
  return json_build_object(
    'ok', true,
    'client', v_name,
    'upload_key', s.upload_key,
    'preview', s.admin,
    'items', coalesce((
      select json_agg(json_build_object(
        'id', i.id, 'kind', i.kind, 'title', i.title, 'url', i.url,
        'file_path', i.file_path, 'file_name', i.file_name, 'file_size', i.file_size,
        'body', i.body, 'uploaded_by', i.uploaded_by, 'created_at', i.created_at
      ) order by i.position, i.created_at)
      from portal_items i
      where i.client_id = s.client_id
        and (i.code_ids is null or s.admin or s.code_id = any(i.code_ids))
    ), '[]'::json),
    'messages', coalesce((
      select json_agg(json_build_object(
        'id', m.id, 'from_admin', m.from_admin, 'author', m.author, 'body', m.body, 'created_at', m.created_at
      ) order by m.created_at)
      from portal_messages m where m.client_id = s.client_id
    ), '[]'::json)
  );
end;
$$;

create or replace function portal_track(p_token text, p_item uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  s portal_sessions%rowtype;
  v_title text;
begin
  select * into s from portal_sessions where token = p_token and expires_at > now();
  if not found then return; end if;
  select title into v_title from portal_items
  where id = p_item and client_id = s.client_id
    and (code_ids is null or s.admin or s.code_id = any(code_ids));
  if v_title is null then return; end if;
  insert into portal_events (kind, client_id, code_id, item_id, detail, ip, user_agent, admin)
  values ('item_open', s.client_id, s.code_id, p_item, v_title, portal_req('ip'), portal_req('ua'), s.admin);
end;
$$;

-- The update email goes to the whole client, so items limited to some codes don't send it.
create or replace function portal_notify_item() returns trigger
language plpgsql security definer set search_path = public as $fn$
begin
  if new.uploaded_by = 'admin' and new.code_ids is null then
    perform portal_notify_client(new.client_id, 'new files or notes');
  end if;
  return new;
end;
$fn$;
revoke all on function portal_notify_item() from public, anon, authenticated;
