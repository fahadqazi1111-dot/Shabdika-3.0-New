-- ─────────────────────────────────────────────────────────────────────────────
-- Task 64 — STAFF KINDS (admin / moderator) + reliable badge sync
--
-- 1. staff_admins.kind distinguishes 'admin' (blue tick + Shabdika logo) from
--    'moderator' (green tick) staff accounts.
-- 2. admin_create_staff gains an optional admin_kind parameter (defaults to
--    'admin' so existing app builds keep working).
-- 3. sync_admin_status_for_email now:
--      • writes role='admin' OR role='moderator' on the matching users row,
--      • appends the matching badge ('admin' / 'moderator') to users.badges so
--        the profile header renders the Shabdika logo / green tick,
--      • propagates verification to the staff member's posts
--        (author_is_admin only for real admins),
--      • on demote, removes the badge and demotes the role.
-- ─────────────────────────────────────────────────────────────────────────────

ALTER TABLE public.staff_admins
  ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'admin';

UPDATE public.staff_admins
   SET kind = 'admin'
 WHERE kind IS NULL OR kind NOT IN ('admin', 'moderator');

CREATE OR REPLACE FUNCTION public.admin_create_staff(
  admin_name     text,
  admin_email    text,
  admin_password text,
  admin_roles    text[],
  admin_kind     text DEFAULT 'admin'
)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
  INSERT INTO public.staff_admins (name, email, password, roles, is_active, kind)
  VALUES (
    admin_name,
    lower(admin_email),
    admin_password,
    admin_roles,
    true,
    CASE WHEN lower(coalesce(admin_kind, 'admin')) = 'moderator'
         THEN 'moderator' ELSE 'admin' END
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_admin_status_for_email(
  target_email text,
  p_kind       text DEFAULT 'admin'
)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  is_active_staff boolean;
  target_uid      text;
  badge           text;
  new_role        text;
BEGIN
  IF target_email IS NULL OR length(target_email) = 0 THEN RETURN; END IF;

  SELECT EXISTS(
    SELECT 1 FROM staff_admins
     WHERE lower(email) = lower(target_email)
       AND COALESCE(is_active, true) = true
  ) INTO is_active_staff;

  -- Capture the UID so we can sync the post-level snapshots too.
  SELECT uid INTO target_uid
    FROM users
   WHERE lower(email) = lower(target_email)
   ORDER BY created_at DESC
   LIMIT 1;

  badge    := CASE WHEN lower(coalesce(p_kind, 'admin')) = 'moderator'
                   THEN 'moderator' ELSE 'admin' END;
  new_role := CASE WHEN badge = 'moderator' THEN 'moderator' ELSE 'admin' END;

  IF is_active_staff THEN
    UPDATE users
       SET role       = new_role,
           is_verified = true,
           badges = CASE
                      WHEN coalesce(badges, ARRAY[]::text[]) @> ARRAY[badge]::text[]
                        THEN badges
                      ELSE array_append(coalesce(badges, ARRAY[]::text[]), badge)
                    END
     WHERE lower(email) = lower(target_email);

    -- Propagate verification + staff flag to every authored post so the
    -- badge shows everywhere the feed renders (home, profile, search).
    IF target_uid IS NOT NULL THEN
      UPDATE posts
         SET author_is_verified = true,
             author_is_admin    = (badge = 'admin')
       WHERE author_uid = target_uid;
    END IF;
  ELSE
    UPDATE users
       SET role        = 'writer',
           is_verified = false,
           badges = array_remove(
                      array_remove(coalesce(badges, ARRAY[]::text[]), 'admin'),
                      'moderator')
     WHERE lower(email) = lower(target_email)
       AND role IN ('admin', 'moderator');

    IF target_uid IS NOT NULL THEN
      UPDATE posts
         SET author_is_verified = false,
             author_is_admin    = false
       WHERE author_uid = target_uid;
    END IF;
  END IF;
END;
$function$;
