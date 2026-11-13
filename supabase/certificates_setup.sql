-- ═══════════════════════════════════════════════════════════════════
-- SHABDIKA 2.0 — Certificate system
--   • certificate_templates : 5 prebuilt premium templates (English only)
--   • award_certificates    : auto-issued on every monthly award
--   • admin RPCs            : manage templates + issued certificates
-- ═══════════════════════════════════════════════════════════════════

-- ── 1. Templates ────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.certificate_templates (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug        text NOT NULL UNIQUE,
  name        text NOT NULL,
  description text,
  config      jsonb NOT NULL DEFAULT '{}'::jsonb,
  is_premium  boolean NOT NULL DEFAULT true,
  is_active   boolean NOT NULL DEFAULT true,
  is_default  boolean NOT NULL DEFAULT false,
  sort_order  integer NOT NULL DEFAULT 0,
  created_at  timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.certificate_templates ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS certificate_templates_read ON public.certificate_templates;
CREATE POLICY certificate_templates_read ON public.certificate_templates
  FOR SELECT USING (true);

DROP POLICY IF EXISTS certificate_templates_admin_write ON public.certificate_templates;
CREATE POLICY certificate_templates_admin_write ON public.certificate_templates
  FOR ALL USING (public.is_shabdika_admin()) WITH CHECK (public.is_shabdika_admin());

INSERT INTO public.certificate_templates (slug, name, description, config, sort_order, is_default)
VALUES
('ivory_prestige', 'Ivory Prestige',
 'Classic cream paper, royal purple header, double gold frame and a golden seal.',
 '{"dark":false,"paperTop":"#FFFDF6","paperBottom":"#F3E7CC","headerTop":"#3B1E6E","headerBottom":"#241047","accent":"#D4A017","accentSoft":"#B8860B","titleColor":"#2A1450","textColor":"#5F5233","nameColor":"#8A6D1D","pillBg":"#F7EFD9","pillBorder":"#D4A017","frame":"double","seal":"gold","watermark":"feather","corners":"flourish"}'::jsonb,
 1, true),
('royal_amethyst', 'Royal Amethyst',
 'Deep royal purple paper with gold ornaments, lace frame and a laurel seal.',
 '{"dark":true,"paperTop":"#2A1450","paperBottom":"#140A2A","headerTop":"#1C0E3E","headerBottom":"#120826","accent":"#D4A017","accentSoft":"#E8C15A","titleColor":"#F5E7C1","textColor":"#CBB688","nameColor":"#F0D98C","pillBg":"#241247","pillBorder":"#D4A017","frame":"lace","seal":"laurel","watermark":"laurel","corners":"flourish"}'::jsonb,
 2, false),
('emerald_laurel', 'Emerald Laurel',
 'Emerald green paper with champagne gold, column frame and a medal seal.',
 '{"dark":true,"paperTop":"#0F3D2E","paperBottom":"#082018","headerTop":"#0A2C21","headerBottom":"#061A13","accent":"#E3C77B","accentSoft":"#C9A94F","titleColor":"#F3E9C8","textColor":"#C9CBB6","nameColor":"#EED88F","pillBg":"#0D3226","pillBorder":"#E3C77B","frame":"columns","seal":"medal","watermark":"quill","corners":"leaf"}'::jsonb,
 3, false),
('onyx_gold', 'Onyx Gold',
 'Black onyx paper with rich gold art-deco lines and a star seal.',
 '{"dark":true,"paperTop":"#191721","paperBottom":"#0B0A10","headerTop":"#131118","headerBottom":"#0A090E","accent":"#E8C15A","accentSoft":"#B98F3E","titleColor":"#F1E3BC","textColor":"#B8AF9A","nameColor":"#EFCF7E","pillBg":"#17151E","pillBorder":"#E8C15A","frame":"deco","seal":"star","watermark":"star","corners":"diamond"}'::jsonb,
 4, false),
('rose_gold_blush', 'Rose Gold Blush',
 'Soft blush paper with rose-gold ribbon frame and a wax seal.',
 '{"dark":false,"paperTop":"#FFF8F4","paperBottom":"#F9E7DE","headerTop":"#8C4A56","headerBottom":"#5C2E36","accent":"#B76E79","accentSoft":"#C98B94","titleColor":"#5C2E36","textColor":"#7A5560","nameColor":"#A65A64","pillBg":"#FBEFEA","pillBorder":"#B76E79","frame":"ribbon","seal":"wax","watermark":"feather","corners":"swirl"}'::jsonb,
 5, false)
ON CONFLICT (slug) DO UPDATE
  SET name = EXCLUDED.name,
      description = EXCLUDED.description,
      config = EXCLUDED.config,
      sort_order = EXCLUDED.sort_order;

-- ── 2. Issued award certificates ───────────────────────────────────
CREATE TABLE IF NOT EXISTS public.award_certificates (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  award_id         uuid UNIQUE REFERENCES public.monthly_awards(id) ON DELETE CASCADE,
  user_uid         text NOT NULL REFERENCES public.users(uid) ON DELETE CASCADE,
  template_id      uuid REFERENCES public.certificate_templates(id) ON DELETE SET NULL,
  category         text NOT NULL,
  category_label   text NOT NULL,
  winner_name      text NOT NULL,
  username         text,
  month            date NOT NULL,
  points           integer,
  note             text,
  certificate_code text NOT NULL UNIQUE,
  issued_by        text,
  created_at       timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS award_certificates_user_idx ON public.award_certificates (user_uid, created_at DESC);

ALTER TABLE public.award_certificates ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS award_certificates_read ON public.award_certificates;
CREATE POLICY award_certificates_read ON public.award_certificates
  FOR SELECT USING (user_uid = auth.uid()::text OR public.is_shabdika_admin());

-- ── 3. Auto-issue certificate inside award_monthly_award ───────────
CREATE OR REPLACE FUNCTION public.award_monthly_award(
  p_user_uid text, p_category text, p_year integer, p_month integer,
  p_points integer DEFAULT 50, p_note text DEFAULT NULL::text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_admin    text := auth.uid()::text;
  v_name     text;
  v_username text;
  v_label    text;
  v_note     text;
  v_points   int;
  v_month    date;
  v_award    uuid;
  v_template uuid;
  v_code     text;
begin
  if v_admin is null then raise exception 'Not authenticated'; end if;
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can give monthly awards';
  end if;

  if p_category not in ('writer_of_the_month','consistent_writer',
                        'community_champion','rising_writer','best_voice_creator') then
    raise exception 'Invalid award category';
  end if;
  if p_month is null or p_month < 1 or p_month > 12 then
    raise exception 'Month must be between 1 and 12';
  end if;
  if p_year is null or p_year < 2024 or p_year > 2100 then
    raise exception 'Year must be between 2024 and 2100';
  end if;

  v_points := coalesce(p_points, 50);
  if v_points < 1 or v_points > 10000 then
    raise exception 'Points must be between 1 and 10000';
  end if;

  v_note := nullif(left(trim(coalesce(p_note, '')), 500), '');

  select display_name, username into v_name, v_username
    from public.users where uid = p_user_uid;
  if not found then raise exception 'User not found'; end if;

  v_month := make_date(p_year, p_month, 1);
  v_label := case p_category
    when 'writer_of_the_month' then 'Writer of the Month'
    when 'consistent_writer'   then 'Consistent Writer'
    when 'community_champion'  then 'Community Champion'
    when 'rising_writer'       then 'Rising Writer'
    else 'Best Voice Creator'
  end;

  -- idempotent: one award per (user, category, month) — monthly_awards_unique
  if exists (
    select 1 from public.monthly_awards
    where month = v_month and category = p_category and user_uid = p_user_uid
  ) then
    return;
  end if;

  begin
    insert into public.monthly_awards
      (month, category, user_uid, public_name, status,
       approved_by, approved_at, points, note, awarded_by)
    values
      (v_month, p_category, p_user_uid, coalesce(nullif(trim(v_name), ''), 'Writer'),
       'published', v_admin, now(), v_points, v_note, v_admin)
    returning id into v_award;
  exception when unique_violation then
    return; -- concurrent duplicate: same idempotent no-op
  end;

  -- Points ledger (event 'monthly_award', idempotent via its own unique index)
  perform public.award_points(
    p_user_uid, 'monthly_award', v_points,
    format('%s-%s-%s', p_category, p_year, p_month),
    format('Monthly award: %s (%s %s)', v_label, trim(to_char(v_month, 'Month')), p_year));

  -- In-app notification
  insert into public.notifications
    (recipient_uid, sender_uid, sender_name, type, target_id, content)
  values
    (p_user_uid, v_admin, 'Team Shabdika', 'leaderboard', v_award::text,
     format('Aapko %s award mila hai!', v_label));

  -- ── Auto-issue the award certificate (premium English templates) ──
  select id into v_template
    from public.certificate_templates
   where is_active and is_default
   order by sort_order
   limit 1;

  v_code := 'SHB-AWD-' || to_char(v_month, 'YYMM') || '-'
            || upper(left(replace(v_award::text, '-', ''), 6));

  insert into public.award_certificates
    (award_id, user_uid, template_id, category, category_label,
     winner_name, username, month, points, note, certificate_code, issued_by)
  values
    (v_award, p_user_uid, v_template, p_category, v_label,
     coalesce(nullif(trim(v_name), ''), 'Writer'), v_username,
     v_month, v_points, v_note, v_code, v_admin)
  on conflict (award_id) do nothing;
end
$function$;

-- ── 4. Admin RPCs — templates ──────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_list_certificate_templates()
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can manage certificate templates';
  end if;
  return coalesce((
    select json_agg(json_build_object(
      'id',           t.id,
      'slug',         t.slug,
      'name',         t.name,
      'description',  t.description,
      'config',       t.config,
      'is_premium',   t.is_premium,
      'is_active',    t.is_active,
      'is_default',   t.is_default,
      'sort_order',   t.sort_order,
      'issued_count', (select count(*) from public.award_certificates c where c.template_id = t.id)
    ) order by t.sort_order, t.created_at)
    from public.certificate_templates t), '[]'::json);
end
$function$;

CREATE OR REPLACE FUNCTION public.admin_upsert_certificate_template(
  p_id uuid DEFAULT NULL::uuid, p_slug text DEFAULT NULL::text,
  p_name text DEFAULT NULL::text, p_description text DEFAULT NULL::text,
  p_config jsonb DEFAULT NULL::jsonb, p_is_active boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_id   uuid;
  v_slug text;
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can manage certificate templates';
  end if;
  if p_name is null or length(btrim(p_name)) = 0 then
    raise exception 'Template name is required';
  end if;

  if p_id is not null then
    update public.certificate_templates
       set name        = coalesce(p_name, name),
           description = coalesce(p_description, description),
           config      = coalesce(p_config, config),
           is_active   = coalesce(p_is_active, is_active)
     where id = p_id
    returning id into v_id;
    if not found then raise exception 'Template not found'; end if;
    return v_id;
  end if;

  v_slug := coalesce(nullif(btrim(p_slug), ''),
                     'tpl_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));

  insert into public.certificate_templates
    (slug, name, description, config, is_active, sort_order)
  values
    (v_slug, btrim(p_name), p_description, coalesce(p_config, '{}'::jsonb),
     coalesce(p_is_active, true),
     coalesce((select max(sort_order) from public.certificate_templates), 0) + 1)
  returning id into v_id;
  return v_id;
end
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_default_certificate_template(p_template_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can manage certificate templates';
  end if;
  if not exists (select 1 from public.certificate_templates where id = p_template_id) then
    raise exception 'Template not found';
  end if;
  update public.certificate_templates set is_default = false where is_default;
  update public.certificate_templates set is_default = true, is_active = true where id = p_template_id;
end
$function$;

CREATE OR REPLACE FUNCTION public.admin_delete_certificate_template(p_template_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can manage certificate templates';
  end if;
  if exists (select 1 from public.certificate_templates where id = p_template_id and is_default) then
    raise exception 'Set another template as default before removing this one';
  end if;
  delete from public.certificate_templates where id = p_template_id;
  if not found then raise exception 'Template not found'; end if;
end
$function$;

-- ── 5. Admin RPCs — issued certificates ────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_list_award_certificates(p_limit integer DEFAULT 100)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can manage certificates';
  end if;
  return coalesce((
    select json_agg(json_build_object(
      'id',               c.id,
      'certificate_code', c.certificate_code,
      'user_uid',         c.user_uid,
      'winner_name',      c.winner_name,
      'username',         c.username,
      'category',         c.category,
      'category_label',   c.category_label,
      'month',            c.month,
      'points',           c.points,
      'note',             c.note,
      'template_id',      c.template_id,
      'template_name',    t.name,
      'created_at',       c.created_at
    ) order by c.created_at desc)
    from (select * from public.award_certificates
           order by created_at desc limit greatest(coalesce(p_limit, 100), 1)) c
    left join public.certificate_templates t on t.id = c.template_id), '[]'::json);
end
$function$;

CREATE OR REPLACE FUNCTION public.admin_revoke_award_certificate(p_certificate_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $function$
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can manage certificates';
  end if;
  delete from public.award_certificates where id = p_certificate_id;
  if not found then raise exception 'Certificate not found'; end if;
end
$function$;

-- ── 6. Backfill certificates for awards already issued ─────────────
INSERT INTO public.award_certificates
  (award_id, user_uid, template_id, category, category_label,
   winner_name, username, month, points, note, certificate_code, issued_by)
SELECT
  a.id,
  a.user_uid,
  (select id from public.certificate_templates where is_default order by sort_order limit 1),
  a.category,
  case a.category
    when 'writer_of_the_month' then 'Writer of the Month'
    when 'consistent_writer'   then 'Consistent Writer'
    when 'community_champion'  then 'Community Champion'
    when 'rising_writer'       then 'Rising Writer'
    else 'Best Voice Creator'
  end,
  coalesce(nullif(trim(a.public_name), ''), 'Writer'),
  u.username,
  a.month,
  a.points,
  a.note,
  'SHB-AWD-' || to_char(a.month, 'YYMM') || '-' || upper(left(replace(a.id::text, '-', ''), 6)),
  a.awarded_by
FROM public.monthly_awards a
LEFT JOIN public.users u ON u.uid = a.user_uid
ON CONFLICT (award_id) DO NOTHING;
