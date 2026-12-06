-- Add is_private column to users table for profile privacy toggle.
ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS is_private BOOLEAN NOT NULL DEFAULT false;

-- Grant authenticated users permission to update their own privacy setting.
GRANT UPDATE (is_private) ON public.users TO authenticated;

-- Reload PostgREST schema cache so the new column is visible immediately.
NOTIFY pgrst, 'reload schema';
