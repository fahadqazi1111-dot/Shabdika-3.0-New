-- ─────────────────────────────────────────────────────────────────────────────
--  NOTIFICATIONS TABLE
-- ─────────────────────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS notifications (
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
