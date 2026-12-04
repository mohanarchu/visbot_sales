-- A lead can be handed to more than one sales person.
--
-- Safe to re-run. Applied AFTER schema-users.sql, because it reads the
-- single-assignee column that file adds and points at the users table.
--
-- Why a table rather than more columns: two people on a lead today, three
-- tomorrow, and each assignment is worth a date and the name of whoever made
-- it. `leads.owner_user_id` and the free-text `leads.owner` stay, kept in step
-- by server/assignees.js — the first assignee's id and all their names — so the
-- CSV export, the older server-rendered pages and anything reading the table
-- directly keep working.

CREATE TABLE IF NOT EXISTS lead_owners (
  lead_id     INT NOT NULL REFERENCES leads (id) ON DELETE CASCADE,
  user_id     INT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  assigned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- Who handed it over. Kept even if that person's own account goes.
  assigned_by INT REFERENCES users (id) ON DELETE SET NULL,
  PRIMARY KEY (lead_id, user_id)
);

-- "Everything assigned to me" is the sales app's main query.
CREATE INDEX IF NOT EXISTS lead_owners_user_idx ON lead_owners (user_id);

-- Whoever was already named on a lead becomes its first assignee, so nobody
-- loses a lead the day this is applied.
INSERT INTO lead_owners (lead_id, user_id)
SELECT id, owner_user_id FROM leads WHERE owner_user_id IS NOT NULL
ON CONFLICT DO NOTHING;
