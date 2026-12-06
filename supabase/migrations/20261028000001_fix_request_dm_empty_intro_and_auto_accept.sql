-- ============================================================================
--  SHABDIKA 2.0 — HOTFIX: profile Message button ("Message cannot be empty")
-- ============================================================================
--  Bug: request_dm() validated p_intro unconditionally, but the app sends
--  intro = '' when opening a chat from a profile → validate_chat_text('')
--  raised 'Message cannot be empty' on EVERY tap. The Message button never
--  worked end-to-end.
--
--  Fix:
--   1) Intro is OPTIONAL — validate + insert only when non-empty text given.
--   2) Mutual-follow conversations now start ACTIVE (no redundant accept
--      step): the follow-back IS the consent, and request_dm already gates
--      on are_mutual_follows + dm_blocked_between. Instagram-style UX:
--      tap Message → chat opens → type → send.
--   3) Legacy 'pending' rows (never creatable before this fix, but be safe)
--      are upgraded to 'active' on next tap.
--   4) 'declined' rows still re-open as 'pending' — we respect the earlier
--      decline; the other person gets Accept/Decline again (or can block).
--
--  UNCHANGED security: auth check, mutual-follow gate, block list,
--  validate_chat_text() for every non-empty message (rooms/DMs alike).
--  accept_dm / decline_dm / send_dm stay as-is.
-- ============================================================================

create or replace function public.request_dm(p_target_uid text, p_intro text default '')
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_lo    text;
  v_hi    text;
  v_conv  uuid;
  v_clean text;
  v_existing record;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_target_uid is null or p_target_uid = v_uid then
    raise exception 'Invalid recipient';
  end if;
  if not exists (select 1 from public.users u where u.uid = p_target_uid) then
    raise exception 'User not found';
  end if;
  if not public.are_mutual_follows(v_uid, p_target_uid) then
    raise exception 'You can only message people who follow you back';
  end if;
  if public.dm_blocked_between(v_uid, p_target_uid) then
    raise exception 'You cannot message this user';
  end if;

  v_lo := least(v_uid, p_target_uid);
  v_hi := greatest(v_uid, p_target_uid);

  select * into v_existing from public.dm_conversations
  where user_a = v_lo and user_b = v_hi;

  if found then
    if v_existing.status = 'active' then
      return v_existing.id;  -- already chatting
    end if;
    if v_existing.status = 'pending' then
      -- Mutual follow already verified above → open the chat right away.
      update public.dm_conversations
         set status = 'active', accepted_at = coalesce(v_existing.accepted_at, now())
       where id = v_existing.id;
      return v_existing.id;
    end if;
    -- declined → re-open as a fresh request (respect the earlier decline)
    update public.dm_conversations
       set status = 'pending', requested_by = v_uid, accepted_at = null
     where id = v_existing.id;
    v_conv := v_existing.id;
  else
    -- Fresh mutual-follow conversation → active immediately.
    insert into public.dm_conversations (user_a, user_b, status, requested_by)
    values (v_lo, v_hi, 'active', v_uid)
    returning id into v_conv;
  end if;

  -- Intro is OPTIONAL: validate + insert ONLY when a non-empty text was sent.
  if p_intro is not null and btrim(p_intro) <> '' then
    v_clean := public.validate_chat_text(p_intro, 2000);
    insert into public.dm_messages (conversation_id, sender_uid, content)
    values (v_conv, v_uid, v_clean);
  end if;

  return v_conv;
end $$;
