-- ─────────────────────────────────────────────────────────────────────────────
--  SUPABASE RPC FUNCTIONS FOR ATOMIC UPDATES
-- ─────────────────────────────────────────────────────────────────────────────

-- Increment likes count on a post
create or replace function increment_likes(post_id text)
returns void as $$
begin
  update posts
  set likes_count = likes_count + 1
  where id = post_id;
end;
$$ language plpgsql;

-- Decrement likes count on a post
create or replace function decrement_likes(post_id text)
returns void as $$
begin
  update posts
  set likes_count = likes_count - 1
  where id = post_id;
end;
$$ language plpgsql;

-- Increment reposts count on a post
create or replace function increment_reposts(post_id text)
returns void as $$
begin
  update posts
  set reposts_count = reposts_count + 1
  where id = post_id;
end;
$$ language plpgsql;

-- Decrement reposts count on a post
create or replace function decrement_reposts(post_id text)
returns void as $$
begin
  update posts
  set reposts_count = reposts_count - 1
  where id = post_id;
end;
$$ language plpgsql;

-- Increment comments count on a post
create or replace function increment_comments(post_id text)
returns void as $$
begin
  update posts
  set comments_count = comments_count + 1
  where id = post_id;
end;
$$ language plpgsql;

-- Decrement comments count on a post
create or replace function decrement_comments(post_id text)
returns void as $$
begin
  update posts
  set comments_count = comments_count - 1
  where id = post_id;
end;
$$ language plpgsql;

-- Increment shares count on a post
create or replace function increment_shares(post_id text)
returns void as $$
begin
  update posts
  set shares_count = shares_count + 1
  where id = post_id;
end;
$$ language plpgsql;

-- ─────────────────────────────────────────────────────────────────────────────
--  SAVED POSTS
-- ─────────────────────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS saved_posts (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id TEXT NOT NULL,
    post_id TEXT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT now(),
    UNIQUE(user_id, post_id)
);

CREATE TABLE IF NOT EXISTS hashtags (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    name TEXT UNIQUE NOT NULL,
    posts_count INTEGER DEFAULT 0,
    created_at TIMESTAMPTZ DEFAULT now()
);

-- ─────────────────────────────────────────────────────────────────────────────
--  ADMIN & MODERATION
-- ─────────────────────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS reports (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    post_id TEXT NOT NULL,
    reporter_uid TEXT NOT NULL,
    author_uid TEXT NOT NULL,
    reason TEXT NOT NULL,
    status TEXT DEFAULT 'pending', -- 'pending', 'resolved'
    created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS challenges (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    title TEXT NOT NULL,
    description TEXT NOT NULL,
    badge_icon TEXT,
    is_active BOOLEAN DEFAULT TRUE,
    category TEXT DEFAULT 'Poetry',
    created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS staff_admins (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    uid TEXT UNIQUE NOT NULL,
    name TEXT NOT NULL,
    email TEXT NOT NULL,
    roles TEXT[] DEFAULT '{}',
    is_active BOOLEAN DEFAULT TRUE,
    created_at TIMESTAMPTZ DEFAULT now()
);

CREATE TABLE IF NOT EXISTS admin_config (
    key TEXT PRIMARY KEY,
    value TEXT
);




-- Increment followers count on a user
create or replace function increment_followers(user_uid text)
returns void as $$
begin
  update users
  set followers_count = followers_count + 1
  where uid = user_uid;
end;
$$ language plpgsql;

-- Decrement followers count on a user
create or replace function decrement_followers(user_uid text)
returns void as $$
begin
  update users
  set followers_count = followers_count - 1
  where uid = user_uid;
end;
$$ language plpgsql;

-- Increment following count on a user
create or replace function increment_following(user_uid text)
returns void as $$
begin
  update users
  set following_count = following_count + 1
  where uid = user_uid;
end;
$$ language plpgsql;

-- Decrement following count on a user
create or replace function decrement_following(user_uid text)
returns void as $$
begin
  update users
  set following_count = following_count - 1
  where uid = user_uid;
end;
$$ language plpgsql;

-- ─────────────────────────────────────────────────────────────────────────────
--  COMMENT LIKES
-- ─────────────────────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS comment_likes (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id TEXT NOT NULL,
    comment_id TEXT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT now(),
    UNIQUE(user_id, comment_id)
);

-- Increment likes count on a comment
create or replace function increment_comment_likes(comment_id_param text)
returns void as $$
begin
  update comments
  set likes_count = likes_count + 1
  where id = comment_id_param;
end;
$$ language plpgsql;

-- Decrement likes count on a comment
create or replace function decrement_comment_likes(comment_id_param text)
returns void as $$
begin
  update comments
  set likes_count = likes_count - 1
  where id = comment_id_param;
end;
$$ language plpgsql;

-- ─────────────────────────────────────────────────────────────────────────────
--  LIVE ROOMS
-- ─────────────────────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS live_rooms (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    title TEXT NOT NULL,
    host_uid TEXT NOT NULL,
    host_name TEXT NOT NULL,
    host_image TEXT,
    room_image_url TEXT,
    co_host_uid TEXT,
    participants TEXT[] DEFAULT '{}',
    pending_requests TEXT[] DEFAULT '{}',
    roles JSONB DEFAULT '{}',
    stage_limit INTEGER DEFAULT 10,
    is_live BOOLEAN DEFAULT TRUE,
    is_talking BOOLEAN DEFAULT FALSE,
    invited_followers TEXT[] DEFAULT '{}',
    created_at TIMESTAMPTZ DEFAULT now()
);

CREATE OR REPLACE FUNCTION admin_join_room(p_room_id UUID, p_user_id TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET participants = array_append(participants, p_user_id),
        roles = roles || jsonb_build_object(p_user_id, 'admin')
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION accept_room_invitation(p_room_id UUID, p_user_id TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET invited_followers = array_remove(invited_followers, p_user_id),
        participants = array_append(participants, p_user_id),
        roles = roles || jsonb_build_object(p_user_id, 'speaker')
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION request_to_join_room(p_room_id UUID, p_user_id TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET pending_requests = array_append(pending_requests, p_user_id)
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION leave_room(p_room_id UUID, p_user_id TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET participants = array_remove(participants, p_user_id),
        pending_requests = array_remove(pending_requests, p_user_id),
        roles = roles - p_user_id
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION kick_from_room(p_room_id UUID, p_target_uid TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET participants = array_remove(participants, p_target_uid),
        pending_requests = array_remove(pending_requests, p_target_uid),
        roles = roles - p_target_uid
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION invite_follower_to_room(p_room_id UUID, p_target_uid TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET invited_followers = array_append(invited_followers, p_target_uid)
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION accept_join_request(p_room_id UUID, p_target_uid TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET pending_requests = array_remove(pending_requests, p_target_uid),
        participants = array_append(participants, p_target_uid),
        roles = roles || jsonb_build_object(p_target_uid, 'speaker')
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION decline_join_request(p_room_id UUID, p_target_uid TEXT)
RETURNS VOID AS $$
BEGIN
    UPDATE live_rooms
    SET pending_requests = array_remove(pending_requests, p_target_uid)
    WHERE id = p_room_id;
END;
$$ LANGUAGE plpgsql;
CREATE TABLE IF NOT EXISTS saved_posts (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id TEXT NOT NULL,
    post_id TEXT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT now(),
    UNIQUE(user_id, post_id)
);
