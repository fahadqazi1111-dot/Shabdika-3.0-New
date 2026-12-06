-- ─────────────────────────────────────────────────────────────────────────────
--  NOTIFICATIONS TABLE
-- ─────────────────────────────────────────────────────────────────────────────

DROP TABLE IF EXISTS notifications CASCADE;

CREATE TABLE notifications (
    id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
    recipient_uid TEXT NOT NULL,
    sender_uid TEXT NOT NULL,
    sender_name TEXT,
    sender_image TEXT,
    type TEXT NOT NULL, -- 'like', 'comment', 'follow', 'repost', 'reply', 'system', etc.
    target_id TEXT, -- ID of the post, user, or room
    content TEXT,
    is_read BOOLEAN DEFAULT FALSE,
    count INTEGER DEFAULT 1,
    created_at TIMESTAMPTZ DEFAULT now()
);

-- Index for fetching a user's notifications
CREATE INDEX IF NOT EXISTS idx_notifications_recipient ON notifications(recipient_uid, created_at DESC);

-- Index for checking existing unread notifications to increment count
CREATE INDEX IF NOT EXISTS idx_notifications_lookup ON notifications(recipient_uid, type, target_id, is_read);


-- ─────────────────────────────────────────────────────────────────────────────
--  RPC FUNCTIONS FOR COUNTERS (ENSURE THESE ARE DEPLOYED)
-- ─────────────────────────────────────────────────────────────────────────────

-- Increment Followers
CREATE OR REPLACE FUNCTION increment_followers(user_uid TEXT)
RETURNS void AS $$
BEGIN
  UPDATE users SET followers_count = followers_count + 1 WHERE uid = user_uid;
END;
$$ LANGUAGE plpgsql;

-- Decrement Followers
CREATE OR REPLACE FUNCTION decrement_followers(user_uid TEXT)
RETURNS void AS $$
BEGIN
  UPDATE users SET followers_count = followers_count - 1 WHERE uid = user_uid;
END;
$$ LANGUAGE plpgsql;

-- Increment Following
CREATE OR REPLACE FUNCTION increment_following(user_uid TEXT)
RETURNS void AS $$
BEGIN
  UPDATE users SET following_count = following_count + 1 WHERE uid = user_uid;
END;
$$ LANGUAGE plpgsql;

-- Decrement Following
CREATE OR REPLACE FUNCTION decrement_following(user_uid TEXT)
RETURNS void AS $$
BEGIN
  UPDATE users SET following_count = following_count - 1 WHERE uid = user_uid;
END;
$$ LANGUAGE plpgsql;
