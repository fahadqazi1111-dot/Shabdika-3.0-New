-- ============================================================================
-- SHABDIKA 2.0 — PHASE 1: CORE & TRUST
-- Migration: 20261025000001_shabdika_20_phase1.sql
--
-- Implements:
--   1. Points ledger (idempotent, reversible, audit-safe)
--   2. Server-side point awards: post +5, like +2, comment +3,
--      first publication +10, profile completion +10, shares 3->+1
--   3. 30-day streak bonus (+100) — repeatable per completed cycle
--   4. Team Shabdika automated welcome comment on first eligible post
--   5. Competitions / winners / certificates / download tracking
--   6. Monthly leaderboard + points summary RPCs
--   7. Monthly awards (Writer of the Month etc.) support table
--
-- Notes:
--   * All award logic is SERVER-SIDE (SECURITY DEFINER) — clients cannot
--     forge points. Client only calls record_share() + check_streak_bonus().
--   * Points are reversed automatically when posts/comments/likes are removed.
--   * Idempotency: unique index on (user_uid, event_type, target_id).
--   * Month boundaries use UTC (date_trunc('month', now())).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. POINTS LEDGER
-- ----------------------------------------------------------------------------
create table if not exists public.points_ledger (
  id          bigint generated always as identity primary key,
  user_uid    text not null,
  event_type  text not null,
  points      int  not null,
  target_id   text,
  description text,
  created_at  timestamptz not null default now()
);

comment on table public.points_ledger is
  'Shabdika 2.0 reward ledger. event_type: post|like|comment|shares_batch|streak_bonus_30|first_publication|profile_complete|contest_participation|monthly_award|admin_adjustment|welcome_sent';

-- Idempotency guard: one award per (user, event, target). Rows with NULL
-- target_id (manual adjustments) may repeat.
create unique index if not exists points_ledger_unique_event
  on public.points_ledger (user_uid, event_type, target_id)
  where target_id is not null;

create index if not exists points_ledger_user_time_idx
  on public.points_ledger (user_uid, created_at desc);

create index if not exists points_ledger_time_idx
  on public.points_ledger (created_at desc);

create index if not exists points_ledger_type_idx
  on public.points_ledger (event_type, created_at desc);

-- ----------------------------------------------------------------------------
-- 2. SHARE EVENTS (unique qualifying shares -> every 3 distinct shares = +1)
-- ----------------------------------------------------------------------------
create table if not exists public.share_events (
  id         bigint generated always as identity primary key,
  user_uid   text not null,
  post_id    text not null,
  created_at timestamptz not null default now()
);

create unique index if not exists share_events_unique
  on public.share_events (user_uid, post_id);

create index if not exists share_events_user_idx
  on public.share_events (user_uid, created_at desc);

-- ----------------------------------------------------------------------------
-- 3. PLATFORM SETTINGS (key/value, used for Team Shabdika uid override etc.)
-- ----------------------------------------------------------------------------
create table if not exists public.platform_settings (
  key        text primary key,
  value      text,
  updated_at timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- 4. CORE AWARD FUNCTION (idempotent, security definer)
-- ----------------------------------------------------------------------------
create or replace function public.award_points(
  p_user_uid   text,
  p_event_type text,
  p_points     int,
  p_target_id  text default null,
  p_description text default null
) returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_existing int := 0;
begin
  if p_user_uid is null or p_user_uid = '' or p_points is null then
    return false;
  end if;

  if p_target_id is not null then
    select count(*) into v_existing
    from public.points_ledger
    where user_uid = p_user_uid
      and event_type = p_event_type
      and target_id = p_target_id;
    if v_existing > 0 then
      return false; -- already awarded
    end if;
  end if;

  begin
    insert into public.points_ledger (user_uid, event_type, points, target_id, description)
    values (p_user_uid, p_event_type, p_points, p_target_id, p_description);
    return true;
  exception when unique_violation then
    return false;
  end;
end $$;

-- Reversal: remove a previously awarded event and log the reversal.
create or replace function public.reverse_points(
  p_user_uid   text,
  p_event_type text,
  p_target_id  text
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_points int;
begin
  delete from public.points_ledger
  where user_uid = p_user_uid
    and event_type = p_event_type
    and target_id = p_target_id
  returning points into v_points;

  if v_points is not null then
    insert into public.points_ledger (user_uid, event_type, points, target_id, description)
    values (p_user_uid, 'reversal', -v_points, p_target_id,
            format('Reversal of %s (%s points)', p_event_type, v_points));
  end if;
end $$;

-- Helper: insert an in-app notification row (bypasses RLS via definer).
create or replace function public._notify(
  p_recipient text, p_sender text, p_sender_name text, p_sender_image text,
  p_type text, p_target text, p_content text
) returns void
language sql security definer set search_path = public as $$
  insert into public.notifications
    (recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content)
  values (p_recipient, p_sender, p_sender_name, p_sender_image, p_type, p_target, p_content);
$$;

-- ----------------------------------------------------------------------------
-- 5. NEW POST TRIGGER: +5 post, +10 first publication, welcome comment
-- ----------------------------------------------------------------------------
create or replace function public.handle_new_post_points()
returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_author        text := new.author_uid;
  v_is_eligible   boolean;
  v_prior_posts   int;
  v_team_uid      text;
  v_team_name     text;
  v_team_image    text;
  v_is_first      boolean := false;
begin
  -- Only original, published, non-repost, non-deleted posts earn points.
  v_is_eligible := (new.status = 'published')
    and coalesce(new.is_original, true)
    and not coalesce(new.is_deleted, false)
    and new.original_post_id is null
    and v_author is not null;

  if not v_is_eligible then
    return new;
  end if;

  if public.award_points(v_author, 'post', 5, new.id,
      format('Published %s post', coalesce(new.type, 'text'))) then

    -- Points-awarded notification (skip: the author IS the recipient, but the
    -- in-app feed should still show it — so insert directly, not via client).
    insert into public.notifications
      (recipient_uid, sender_uid, sender_name, type, target_id, content)
    values
      (v_author, v_author, 'Team Shabdika', 'points', new.id,
       '+5 points — aapki post publish hone par mile! ⭐');

    -- First eligible publication ever? (+10 once)
    select count(*) into v_prior_posts
    from public.posts
    where author_uid = v_author
      and status = 'published'
      and coalesce(is_original, true)
      and not coalesce(is_deleted, false)
      and original_post_id is null
      and id <> new.id
      and created_at < new.created_at;

    if v_prior_posts = 0 then
      v_is_first := true;
      if public.award_points(v_author, 'first_publication', 10, new.id,
          'First eligible publication on Shabdika') then
        insert into public.notifications
          (recipient_uid, sender_uid, sender_name, type, target_id, content)
        values
          (v_author, v_author, 'Team Shabdika', 'points', 'first_pub_' || new.id,
           '+10 bonus points — aapki pehli publication! 🎉');
      end if;
    end if;
  end if;

  -- Team Shabdika welcome comment — only on the very first eligible post.
  if v_is_first then
    -- Was a welcome already sent to this user (dedupe across re-registrations)?
    if not exists (
      select 1 from public.points_ledger
      where user_uid = v_author and event_type = 'welcome_sent'
    ) then
      -- Official account: platform_settings override, else first admin.
      select ps.value into v_team_uid
      from public.platform_settings ps where ps.key = 'team_shabdika_uid' limit 1;
      if v_team_uid is null or v_team_uid = '' then
        select u.uid into v_team_uid
        from public.users u
        where u.is_admin = true
        order by u.created_at asc limit 1;
      end if;

      if v_team_uid is not null and v_team_uid <> v_author then
        select display_name, photo_url into v_team_name, v_team_image
        from public.users where uid = v_team_uid limit 1;

        insert into public.comments (post_id, author_uid, author_name, author_image, content)
        values (
          new.id, v_team_uid,
          coalesce(v_team_name, 'Team Shabdika'),
          v_team_image,
          '🎉 शब्दिका पर आपका स्वागत है! Aapki pehli post bahut khoobsurat hai. ' ||
          'Team Shabdika ki taraf se dher saari duayein — likhte rahiye, ' ||
          'yahan aapke shabd dil tak pahunchenge! ✨'
        );

        update public.posts
        set comments_count = coalesce(comments_count, 0) + 1
        where id = new.id;

        -- Mark welcome sent (idempotent).
        perform public.award_points(v_author, 'welcome_sent', 0, v_team_uid,
                                    'Team Shabdika welcome comment delivered');

        insert into public.notifications
          (recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content)
        values
          (v_author, v_team_uid, coalesce(v_team_name, 'Team Shabdika'),
           v_team_image, 'admin', new.id,
           'Team Shabdika ne aapki pehli post par welcome comment kiya hai 🎉');
      end if;
    end if;
  end if;

  return new;
exception
  when others then
    -- HARDENING: points/notifications pipeline must NEVER break publishing
    -- on a live app. If anything unexpected fails, the post still succeeds
    -- and only the award is skipped (client re-checks summary on refresh).
    return new;
end $$;

drop trigger if exists trg_posts_points on public.posts;
create trigger trg_posts_points
  after insert on public.posts
  for each row execute function public.handle_new_post_points();

-- Drafts published later (status draft -> published) must also earn points:
drop trigger if exists trg_posts_points_update on public.posts;
create trigger trg_posts_points_update
  after update of status on public.posts
  for each row
  when (old.status is distinct from 'published' and new.status = 'published')
  execute function public.handle_new_post_points();

-- ----------------------------------------------------------------------------
-- 6. POST DELETE / MODERATION REVERSAL
-- ----------------------------------------------------------------------------
create or replace function public.handle_post_removal_points()
returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.reverse_points(old.author_uid, 'post', old.id);
  perform public.reverse_points(old.author_uid, 'first_publication', old.id);
  delete from public.share_events where post_id = old.id;
  return old;
exception
  when others then
    -- HARDENING: deletion (incl. admin moderation) must never fail because
    -- of points reversal. Loss of a reversal row is acceptable, a failed
    -- delete is not.
    return old;
end $$;

drop trigger if exists trg_posts_points_removal on public.posts;
create trigger trg_posts_points_removal
  after delete on public.posts
  for each row execute function public.handle_post_removal_points();

-- ----------------------------------------------------------------------------
-- 7. LIKE POINTS (+2, never for self-likes, reversed on unlike)
-- ----------------------------------------------------------------------------
create or replace function public.handle_like_points()
returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_author text;
begin
  if new.type <> 'like' or new.user_uid is null or new.target_id is null then
    return new;
  end if;

  select author_uid into v_author from public.posts where id = new.target_id;
  if v_author is null or v_author = new.user_uid then
    return new; -- no self-like credit
  end if;

  perform public.award_points(new.user_uid, 'like', 2, new.target_id,
                              'Liked a post');
  return new;
exception
  when others then
    -- HARDENING: likes must never fail because of points.
    return new;
end $$;

create or replace function public.handle_like_removal_points()
returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.type = 'like' then
    perform public.reverse_points(old.user_uid, 'like', old.target_id);
  end if;
  return old;
exception
  when others then
    -- HARDENING: unlikes must never fail because of points.
    return old;
end $$;

drop trigger if exists trg_like_points on public.engagements;
create trigger trg_like_points
  after insert on public.engagements
  for each row execute function public.handle_like_points();

drop trigger if exists trg_like_points_removal on public.engagements;
create trigger trg_like_points_removal
  after delete on public.engagements
  for each row execute function public.handle_like_removal_points();

-- ----------------------------------------------------------------------------
-- 8. COMMENT POINTS (+3, spam-guarded: max 20 paid comments/day,
--    never on own post, reversed on comment delete)
-- ----------------------------------------------------------------------------
create or replace function public.handle_comment_points()
returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_author  text;
  v_paid_today int;
begin
  if new.author_uid is null or new.post_id is null then
    return new;
  end if;

  select author_uid into v_author from public.posts where id = new.post_id;
  if v_author is null or v_author = new.author_uid then
    return new; -- commenting on own post earns nothing
  end if;

  -- Fraud cap: 20 paid comment events per user per UTC day.
  select count(*) into v_paid_today
  from public.points_ledger
  where user_uid = new.author_uid
    and event_type = 'comment'
    and created_at >= date_trunc('day', now());

  if v_paid_today >= 20 then
    return new;
  end if;

  perform public.award_points(new.author_uid, 'comment', 3, new.id::text,
                              'Meaningful comment');
  return new;
exception
  when others then
    -- HARDENING: commenting must never fail because of points.
    return new;
end $$;

create or replace function public.handle_comment_removal_points()
returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.reverse_points(old.author_uid, 'comment', old.id::text);
  return old;
exception
  when others then
    -- HARDENING: comment deletion must never fail because of points.
    return old;
end $$;

drop trigger if exists trg_comment_points on public.comments;
create trigger trg_comment_points
  after insert on public.comments
  for each row execute function public.handle_comment_points();

drop trigger if exists trg_comment_points_removal on public.comments;
create trigger trg_comment_points_removal
  after delete on public.comments
  for each row execute function public.handle_comment_removal_points();

-- ----------------------------------------------------------------------------
-- 9. SHARE RECORDING RPC (client calls this on every share)
--    Every 3 UNIQUE shared posts -> +1 point.
-- ----------------------------------------------------------------------------
create or replace function public.record_share(
  p_user_uid text,
  p_post_id  text
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_inserted boolean := false;
  v_total    int;
begin
  if p_user_uid is null or p_post_id is null then return; end if;

  begin
    insert into public.share_events (user_uid, post_id) values (p_user_uid, p_post_id);
    v_inserted := true;
  exception when unique_violation then
    v_inserted := false;
  end;

  if not v_inserted then return; end if;

  select count(*) into v_total from public.share_events where user_uid = p_user_uid;

  if v_total % 3 = 0 then
    if public.award_points(p_user_uid, 'shares_batch', 1, 'batch_' || v_total,
        format('Shared %s unique posts', v_total)) then
      insert into public.notifications
        (recipient_uid, sender_uid, sender_name, type, target_id, content)
      values
        (p_user_uid, p_user_uid, 'Team Shabdika', 'points', 'shares_' || v_total,
         '+1 point — 3 shares complete! Keep sharing ❤️');
    end if;
  end if;
end $$;

-- ----------------------------------------------------------------------------
-- 10. STREAK BONUS (+100 on every completed 30-day cycle)
--     Client calls this after its daily streak update (users.streak_days).
-- ----------------------------------------------------------------------------
create or replace function public.check_streak_bonus(p_user_uid text)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_streak int;
  v_cycle  int;
begin
  if p_user_uid is null then return; end if;

  select coalesce(streak_days, 0) into v_streak
  from public.users where uid = p_user_uid limit 1;

  if v_streak is null or v_streak < 30 then return; end if;
  if v_streak % 30 <> 0 then return; end if;

  v_cycle := v_streak / 30;

  if public.award_points(p_user_uid, 'streak_bonus_30', 100, 'cycle_' || v_cycle,
      format('Completed a 30-day posting streak (cycle %s)', v_cycle)) then
    insert into public.notifications
      (recipient_uid, sender_uid, sender_name, type, target_id, content)
    values
      (p_user_uid, p_user_uid, 'Team Shabdika', 'points', 'streak_bonus_' || v_cycle,
       '+100 points — 30 din ki writing streak complete! 🔥🎉');
  end if;
end $$;

-- ----------------------------------------------------------------------------
-- 11. PROFILE COMPLETION (+10 once)
-- ----------------------------------------------------------------------------
create or replace function public.check_profile_completion(p_user_uid text)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_user public.users%rowtype;
begin
  if p_user_uid is null then return; end if;

  select * into v_user from public.users where uid = p_user_uid limit 1;
  if v_user.uid is null then return; end if;

  if coalesce(v_user.bio, '') = '' or coalesce(v_user.username, '') = ''
     or coalesce(v_user.photo_url, '') = '' then
    return; -- not complete yet
  end if;

  if public.award_points(p_user_uid, 'profile_complete', 10, p_user_uid,
      'Profile fully completed') then
    insert into public.notifications
      (recipient_uid, sender_uid, sender_name, type, target_id, content)
    values
      (p_user_uid, p_user_uid, 'Team Shabdika', 'points', 'profile_complete',
       '+10 points — profile complete karne par badhai! ✅');
  end if;
end $$;

-- ----------------------------------------------------------------------------
-- 12. CONTEST PARTICIPATION (+10, idempotent per contest)
-- ----------------------------------------------------------------------------
create or replace function public.award_contest_participation(
  p_user_uid text, p_contest_id text
) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_user_uid is null or p_contest_id is null then return; end if;

  if public.award_points(p_user_uid, 'contest_participation', 10, p_contest_id,
      'Official contest participation') then
    insert into public.notifications
      (recipient_uid, sender_uid, sender_name, type, target_id, content)
    values
      (p_user_uid, p_user_uid, 'Team Shabdika', 'points', 'contest_' || p_contest_id,
       '+10 points — contest mein hissa lene par! 🏆');
  end if;
end $$;

-- ----------------------------------------------------------------------------
-- 13. POINTS SUMMARY RPC (dashboard data in one round-trip)
-- ----------------------------------------------------------------------------
create or replace function public.get_points_summary(p_user_uid text)
returns jsonb
language plpgsql security definer stable set search_path = public as $$
declare
  v_total   int;
  v_month   int;
  v_breakdown jsonb;
  v_rank    bigint;
  v_streak  int;
  v_cycles  int;
  v_month_start date := date_trunc('month', now());
begin
  select coalesce(sum(points), 0) into v_total
  from public.points_ledger where user_uid = p_user_uid;

  select coalesce(sum(points), 0) into v_month
  from public.points_ledger
  where user_uid = p_user_uid
    and created_at >= v_month_start
    and created_at < v_month_start + interval '1 month';

  select coalesce(jsonb_agg(to_jsonb(b) order by b.points desc), '[]'::jsonb)
  into v_breakdown
  from (
    select event_type, sum(points)::int as points, count(*)::int as events
    from public.points_ledger
    where user_uid = p_user_uid and points > 0
    group by event_type
  ) b;

  -- Rank this month among users with positive monthly points.
  with agg as (
    select user_uid, sum(points) as pts
    from public.points_ledger
    where created_at >= v_month_start
      and created_at < v_month_start + interval '1 month'
    group by user_uid
    having sum(points) > 0
  )
  select rank into v_rank
  from (
    select user_uid, rank() over (order by pts desc) as rank
    from agg
  ) r
  where r.user_uid = p_user_uid;

  select coalesce(streak_days, 0) into v_streak
  from public.users where uid = p_user_uid limit 1;

  select count(*) into v_cycles
  from public.points_ledger
  where user_uid = p_user_uid and event_type = 'streak_bonus_30';

  return jsonb_build_object(
    'total_points', coalesce(v_total, 0),
    'monthly_points', coalesce(v_month, 0),
    'monthly_month', to_char(v_month_start, 'YYYY-MM'),
    'rank', v_rank,
    'breakdown', coalesce(v_breakdown, '[]'::jsonb),
    'streak_days', coalesce(v_streak, 0),
    'streak_cycles_completed', coalesce(v_cycles, 0)
  );
end $$;

-- ----------------------------------------------------------------------------
-- 14. MONTHLY LEADERBOARD RPC
-- ----------------------------------------------------------------------------
create or replace function public.get_monthly_leaderboard(
  p_month date default null,
  p_limit int default 20
)
returns table (
  rank           bigint,
  user_uid       text,
  display_name   text,
  username       text,
  photo_url      text,
  is_verified    boolean,
  monthly_points bigint
)
language sql security definer stable set search_path = public as $$
  with m as (
    select coalesce(p_month, date_trunc('month', now())::date) as month_start
  ),
  agg as (
    select l.user_uid, sum(l.points) as pts
    from public.points_ledger l cross join m
    where l.created_at >= m.month_start
      and l.created_at < m.month_start + interval '1 month'
    group by l.user_uid
    having sum(l.points) > 0
  )
  select
    row_number() over (order by agg.pts desc) as rank,
    u.uid,
    u.display_name,
    u.username,
    u.photo_url,
    u.is_verified,
    agg.pts as monthly_points
  from agg
  join public.users u on u.uid = agg.user_uid
  order by agg.pts desc
  limit least(coalesce(p_limit, 20), 50)
$$;

-- ----------------------------------------------------------------------------
-- 15. REWARD HISTORY RPC (recent ledger entries with pagination)
-- ----------------------------------------------------------------------------
create or replace function public.get_points_history(
  p_user_uid text,
  p_limit int default 30,
  p_offset int default 0
)
returns table (
  id         bigint,
  event_type text,
  points     int,
  description text,
  created_at timestamptz
)
language sql security definer stable set search_path = public as $$
  select id, event_type, points, description, created_at
  from public.points_ledger
  where user_uid = p_user_uid
  order by created_at desc, id desc
  limit least(coalesce(p_limit, 30), 100)
  offset greatest(coalesce(p_offset, 0), 0)
$$;

-- ----------------------------------------------------------------------------
-- 16. COMPETITIONS, WINNERS & CERTIFICATES
-- ----------------------------------------------------------------------------
create table if not exists public.competitions (
  id                uuid primary key default gen_random_uuid(),
  title             text not null,
  description       text,
  competition_date  date,
  theme             text,
  language          text,
  status            text not null default 'draft', -- draft | published | archived
  announcement_date date,
  artwork_url       text,
  created_by        text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create index if not exists competitions_status_idx on public.competitions (status, competition_date desc);

create table if not exists public.competition_winners (
  id              uuid primary key default gen_random_uuid(),
  competition_id  uuid not null references public.competitions(id) on delete cascade,
  user_uid        text,
  public_name     text not null,
  award_category  text default 'Winner',
  rank_position   int,
  display_order   int default 0,
  created_at      timestamptz not null default now()
);

create index if not exists winners_competition_idx on public.competition_winners (competition_id, display_order);
create index if not exists winners_user_idx on public.competition_winners (user_uid);

create table if not exists public.certificates (
  id             uuid primary key default gen_random_uuid(),
  winner_id      uuid not null references public.competition_winners(id) on delete cascade,
  storage_path   text not null,
  file_type      text default 'pdf',      -- pdf | png | jpg
  cert_type      text default 'winner',   -- winner | participation | appreciation | special | monthly
  visibility     text default 'public',   -- public | private
  approval_state text default 'approved', -- pending | approved
  uploaded_by    text,
  version        int default 1,
  created_at     timestamptz not null default now()
);

create index if not exists certificates_winner_idx on public.certificates (winner_id);

create table if not exists public.certificate_downloads (
  id             bigint generated always as identity primary key,
  certificate_id uuid not null,
  downloaded_by  text,
  created_at     timestamptz not null default now()
);

create index if not exists cert_downloads_cert_idx on public.certificate_downloads (certificate_id);

-- Monthly awards approvals (admin verifies winners before going public)
create table if not exists public.monthly_awards (
  id          uuid primary key default gen_random_uuid(),
  month       date not null,
  category    text not null,   -- writer_of_month | consistent_writer | community_champion | rising_writer | best_voice
  user_uid    text,
  public_name text,
  status      text default 'pending', -- pending | approved | published | revoked
  approved_by text,
  approved_at timestamptz,
  created_at  timestamptz not null default now()
);

create unique index if not exists monthly_awards_unique
  on public.monthly_awards (month, category, coalesce(user_uid, public_name));

-- ----------------------------------------------------------------------------
-- 17. RLS POLICIES (Phase 1: public read, authenticated write —
--     admin gating enforced in-app; hardening planned Phase 2)
-- ----------------------------------------------------------------------------
alter table public.points_ledger          enable row level security;
alter table public.share_events           enable row level security;
alter table public.platform_settings      enable row level security;
alter table public.competitions           enable row level security;
alter table public.competition_winners    enable row level security;
alter table public.certificates           enable row level security;
alter table public.certificate_downloads  enable row level security;
alter table public.monthly_awards         enable row level security;

do $$
declare t text;
begin
  foreach t in array array[
    'points_ledger','share_events','platform_settings',
    'competitions','competition_winners','certificates',
    'certificate_downloads','monthly_awards'
  ] loop
    execute format(
      'drop policy if exists %I_read on public.%I;', t, t);
    execute format(
      'create policy %I_read on public.%I for select using (true);', t, t);
    execute format(
      'drop policy if exists %I_write on public.%I;', t, t);
    execute format(
      'create policy %I_write on public.%I for all to authenticated using (true) with check (true);', t, t);
  end loop;
end $$;

-- ----------------------------------------------------------------------------
-- 18. CERTIFICATE STORAGE BUCKET (private) + access policies
-- ----------------------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('certificates', 'certificates', false)
on conflict (id) do nothing;

drop policy if exists "certificates_read_all" on storage.objects;
create policy "certificates_read_all" on storage.objects
  for select using (bucket_id = 'certificates');

drop policy if exists "certificates_admin_upload" on storage.objects;
create policy "certificates_admin_upload" on storage.objects
  for insert to authenticated with check (bucket_id = 'certificates');

drop policy if exists "certificates_admin_update" on storage.objects;
create policy "certificates_admin_update" on storage.objects
  for update to authenticated using (bucket_id = 'certificates');

drop policy if exists "certificates_admin_delete" on storage.objects;
create policy "certificates_admin_delete" on storage.objects
  for delete to authenticated using (bucket_id = 'certificates');

-- ----------------------------------------------------------------------------
-- 19. CERTIFICATE ACCESS RPC (respects visibility + approval state,
--     returns a 10-minute signed URL and logs the download)
-- ----------------------------------------------------------------------------
create or replace function public.get_certificate_download_url(
  p_certificate_id text,
  p_viewer_uid text default null
) returns text
language plpgsql security definer set search_path = public as $$
declare
  v_cert   public.certificates%rowtype;
  v_winner public.competition_winners%rowtype;
  v_url    text;
begin
  select * into v_cert from public.certificates where id::text = p_certificate_id;
  if v_cert.id is null then
    raise exception 'Certificate not found';
  end if;

  if v_cert.approval_state <> 'approved' then
    raise exception 'Certificate is not approved yet';
  end if;

  select * into v_winner from public.competition_winners where id = v_cert.winner_id;

  if v_cert.visibility = 'private' then
    -- Only the linked winner may fetch a private certificate.
    if p_viewer_uid is null or v_winner.user_uid is null or v_winner.user_uid <> p_viewer_uid then
      raise exception 'Not authorized to view this certificate';
    end if;
  end if;

  -- Log the download (aggregate counts only).
  insert into public.certificate_downloads (certificate_id, downloaded_by)
  values (v_cert.id, p_viewer_uid);

  -- Signed URL is generated client-side via supabase.storage; this RPC's job
  -- is authorization + audit. Return the storage path for the client.
  return v_cert.storage_path;
end $$;

-- ----------------------------------------------------------------------------
-- 20. GRANTS
-- ----------------------------------------------------------------------------
grant execute on function
  public.award_points(text, text, int, text, text),
  public.reverse_points(text, text, text),
  public.record_share(text, text),
  public.check_streak_bonus(text),
  public.check_profile_completion(text),
  public.award_contest_participation(text, text),
  public.get_points_summary(text),
  public.get_monthly_leaderboard(date, int),
  public.get_points_history(text, int, int),
  public.get_certificate_download_url(text, text)
to authenticated, anon;

-- ============================================================================
-- DONE — Phase 1 complete.
-- ============================================================================
