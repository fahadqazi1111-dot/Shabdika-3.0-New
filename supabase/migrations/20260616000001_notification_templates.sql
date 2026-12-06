-- Admin notification templates — persists saved templates for the admin dashboard.
CREATE TABLE IF NOT EXISTS notification_templates (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at  timestamptz NOT NULL DEFAULT now(),
  name        text        NOT NULL,
  title       text        NOT NULL,
  body        text        NOT NULL
);

ALTER TABLE notification_templates ENABLE ROW LEVEL SECURITY;

-- Only authenticated users (admins) can access templates.
CREATE POLICY "Authenticated read" ON notification_templates
  FOR SELECT USING (auth.uid() IS NOT NULL);

CREATE POLICY "Authenticated insert" ON notification_templates
  FOR INSERT WITH CHECK (auth.uid() IS NOT NULL);

CREATE POLICY "Authenticated delete" ON notification_templates
  FOR DELETE USING (auth.uid() IS NOT NULL);
