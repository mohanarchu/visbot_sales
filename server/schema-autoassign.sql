-- Hand a new lead to the sales person who covers its state. Safe to re-run.
-- Applied AFTER schema-assignees.sql, because it writes to lead_owners, and
-- after schema-states.sql, because it reads state_id.
--
-- Why a trigger rather than code: a lead reaches this table from seven places
-- — the website enquiry form, WhatsApp, the Meta lead-ads import, the public
-- API, the mobile app and both admin panels. Putting the rule beside the data,
-- next to the trigger that resolves the state in the first place, means none
-- of them has to remember it, and a lead can never arrive by a route that
-- forgot.
--
-- Three deliberate choices:
--
--   * Only users whose role is 'sales' are assigned. Managers and admins
--     already see every lead, so naming one as the owner would say nothing
--     and would bury the real owner in a list of three.
--   * A state nobody covers leaves the lead unassigned, visible to admin
--     only. That is the wanted behaviour, not a gap — somebody looks at it by
--     hand rather than it going to a person who does not work that state.
--   * A lead that already has somebody on it is never touched, so correcting
--     a lead's state later cannot take it away from whoever is working it.

CREATE OR REPLACE FUNCTION leads_auto_assign() RETURNS trigger AS $$
DECLARE
  people   TEXT;
  first_id INT;
  state    TEXT;
BEGIN
  IF NEW.state_id IS NULL THEN RETURN NULL; END IF;
  IF EXISTS (SELECT 1 FROM lead_owners WHERE lead_id = NEW.id) THEN RETURN NULL; END IF;

  INSERT INTO lead_owners (lead_id, user_id)
  SELECT NEW.id, u.id
    FROM users u
    JOIN user_states us ON us.user_id = u.id
   WHERE us.state_id = NEW.state_id
     AND u.role = 'sales'
     AND u.active
  ON CONFLICT (lead_id, user_id) DO NOTHING;

  -- The same two values assignees.js writes, ordered the same way, so the
  -- legacy owner columns stay in step with lead_owners whichever did the
  -- writing. The CSV export and the older API callers read these.
  SELECT string_agg(u.name, ', ' ORDER BY u.name, u.id),
         (array_agg(u.id ORDER BY u.name, u.id))[1]
    INTO people, first_id
    FROM lead_owners lo
    JOIN users u ON u.id = lo.user_id
   WHERE lo.lead_id = NEW.id;

  IF first_id IS NULL THEN RETURN NULL; END IF;   -- nobody covers this state

  UPDATE leads
     SET owner = people, owner_user_id = first_id, updated_at = now()
   WHERE id = NEW.id;

  SELECT s.name INTO state FROM states s WHERE s.id = NEW.state_id;

  INSERT INTO lead_notes (lead_id, note, kind)
  VALUES (NEW.id,
          'Assigned to ' || people || ' automatically — covers ' ||
          coalesce(state, 'this state') || '.',
          'assign');

  RETURN NULL;
END;
$$ LANGUAGE plpgsql;

-- UPDATE OF state_id, not UPDATE, so that writing the owner columns just above
-- cannot set the trigger off again.
DROP TRIGGER IF EXISTS leads_auto_assign_trg ON leads;
CREATE TRIGGER leads_auto_assign_trg
  AFTER INSERT OR UPDATE OF state_id ON leads
  FOR EACH ROW EXECUTE FUNCTION leads_auto_assign();

-- Leads already here that nobody is looking after. Setting state_id to the
-- value it already holds is what runs the rule above over them: the trigger
-- fires on the column being written, not on it changing, so this needs no
-- second copy of the logic and stays correct if the rule is ever edited.
UPDATE leads
   SET state_id = state_id
 WHERE state_id IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM lead_owners lo WHERE lo.lead_id = leads.id);
