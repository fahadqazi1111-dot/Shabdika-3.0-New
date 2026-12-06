-- Follow requests table for private profile gating.
-- A row here means a pending request; accepted rows are moved to follows.
CREATE TABLE IF NOT EXISTS public.follow_requests (
  id           UUID         PRIMARY KEY DEFAULT gen_random_uuid(),
  requester_uid TEXT        NOT NULL REFERENCES public.users(uid) ON DELETE CASCADE,
  target_uid   TEXT         NOT NULL REFERENCES public.users(uid) ON DELETE CASCADE,
  created_at   TIMESTAMPTZ  NOT NULL DEFAULT now(),
  UNIQUE(requester_uid, target_uid)
);

ALTER TABLE public.follow_requests ENABLE ROW LEVEL SECURITY;

-- Requesters can insert/delete their own requests; targets can read and delete (decline).
CREATE POLICY "follow_requests_requester" ON public.follow_requests
  FOR ALL USING (auth.uid()::text = requester_uid);

CREATE POLICY "follow_requests_target_read" ON public.follow_requests
  FOR SELECT USING (auth.uid()::text = target_uid);

CREATE POLICY "follow_requests_target_delete" ON public.follow_requests
  FOR DELETE USING (auth.uid()::text = target_uid);

NOTIFY pgrst, 'reload schema';
