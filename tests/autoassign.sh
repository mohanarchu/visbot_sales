#!/usr/bin/env bash
# Auto-assignment by state (server/schema-autoassign.sql).
#
# Runs against the local database inside a single transaction that is rolled
# back at the end, so it leaves nothing behind and does not care who already
# exists in the database it runs on — the fixture takes the real sales people
# out of the way for the duration and gives them back on rollback.
set -u
cd "$(dirname "$0")/.."

envval() { grep -E "^$1=" server/.env | head -1 | cut -d= -f2- | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"; }
DB="$(envval DATABASE_URL)"
[ -n "$DB" ] || { echo "no DATABASE_URL in server/.env"; exit 1; }

echo "auto-assignment by state"

# The SQL goes to a file rather than straight down a pipe: bash 3.2, which is
# what macOS ships, mis-parses a here-document written inside $( ).
SQLFILE="$(mktemp -t visbot-autoassign)"
trap 'rm -f "$SQLFILE"' EXIT

cat > "$SQLFILE" <<'SQL'
BEGIN;

-- Nobody who really exists should take part, so that the expectations below
-- are about the rule and not about this machine's data.
UPDATE users SET active = false WHERE role = 'sales';

CREATE TEMP TABLE result (ok BOOLEAN, label TEXT) ON COMMIT DROP;
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, expected TEXT, actual TEXT)
RETURNS void AS $$
  INSERT INTO result (ok, label)
  VALUES (coalesce($2, '') = coalesce($3, ''),
          $1 || CASE WHEN coalesce($2,'') = coalesce($3,'') THEN ''
                     ELSE '   expected [' || coalesce($2,'') || ']  got [' || coalesce($3,'') || ']' END);
$$ LANGUAGE sql;

-- ------------------------------------------------------------- the cast
-- Two sales people in different states, a manager covering everything, and a
-- sales person who has left. Only the first two may ever be chosen.
-- phone_key, not phone, is what the users_reachable constraint looks at, so
-- these carry an email instead of reaching into how the app normalises numbers.
INSERT INTO users (name, email, role, password_hash, active) VALUES
  ('ZZAUTO Rep Karnataka', 'zzauto-ka@example.invalid', 'sales',   'x', true),
  ('ZZAUTO Rep Kerala',    'zzauto-kl@example.invalid', 'sales',   'x', true),
  ('ZZAUTO Boss',          'zzauto-boss@example.invalid', 'manager', 'x', true),
  ('ZZAUTO Gone',          'zzauto-gone@example.invalid', 'sales',   'x', false);

INSERT INTO user_states (user_id, state_id)
SELECT u.id, s.id FROM users u, states s
 WHERE u.name = 'ZZAUTO Rep Karnataka' AND s.name = 'Karnataka';
INSERT INTO user_states (user_id, state_id)
SELECT u.id, s.id FROM users u, states s
 WHERE u.name = 'ZZAUTO Rep Kerala' AND s.name = 'Kerala';
INSERT INTO user_states (user_id, state_id)          -- covers every state
SELECT u.id, s.id FROM users u, states s WHERE u.name = 'ZZAUTO Boss';
INSERT INTO user_states (user_id, state_id)          -- covers Kerala, but gone
SELECT u.id, s.id FROM users u, states s
 WHERE u.name = 'ZZAUTO Gone' AND s.name = 'Kerala';

CREATE OR REPLACE FUNCTION pg_temp.owners(lead TEXT) RETURNS TEXT AS $$
  SELECT coalesce(string_agg(u.name, ', ' ORDER BY u.name), '')
    FROM lead_owners lo
    JOIN users u ON u.id = lo.user_id
    JOIN leads l ON l.id = lo.lead_id
   WHERE l.name = $1;
$$ LANGUAGE sql;

-- ------------------------------------------------------------- the checks
INSERT INTO leads (name, phone, state, source, status, priority) VALUES
  ('ZZAUTO one',   '9000000001', 'Karnataka', 'test', 'new', 'medium'),
  ('ZZAUTO two',   '9000000002', 'Kerala',    'test', 'new', 'medium'),
  ('ZZAUTO three', '9000000003', 'karnatak',  'test', 'new', 'medium'),
  ('ZZAUTO four',  '9000000004', 'fgg',       'test', 'new', 'medium'),
  ('ZZAUTO five',  '9000000005', 'Sikkim',    'test', 'new', 'medium'),
  ('ZZAUTO six',   '9000000006', NULL,        'test', 'new', 'medium');

SELECT pg_temp.check('a lead in a covered state is assigned',
       'ZZAUTO Rep Karnataka', pg_temp.owners('ZZAUTO one'));

SELECT pg_temp.check('the owner column is written too',
       'ZZAUTO Rep Karnataka', (SELECT owner FROM leads WHERE name = 'ZZAUTO one'));

SELECT pg_temp.check('owner_user_id points at that same person', 'ZZAUTO Rep Karnataka',
       (SELECT u.name FROM leads l JOIN users u ON u.id = l.owner_user_id
         WHERE l.name = 'ZZAUTO one'));

SELECT pg_temp.check('a note records why it was assigned', '1',
       (SELECT count(*)::text FROM lead_notes n JOIN leads l ON l.id = n.lead_id
         WHERE l.name = 'ZZAUTO one' AND n.kind = 'assign'
           AND n.note LIKE '%covers Karnataka%'));

SELECT pg_temp.check('the manager and the leaver are never picked',
       'ZZAUTO Rep Kerala', pg_temp.owners('ZZAUTO two'));

SELECT pg_temp.check('a misspelt state still routes',
       'ZZAUTO Rep Karnataka', pg_temp.owners('ZZAUTO three'));

SELECT pg_temp.check('an unrecognised state stays unassigned',
       '', pg_temp.owners('ZZAUTO four'));

SELECT pg_temp.check('an unrecognised state leaves the owner column empty',
       '', (SELECT coalesce(owner, '') FROM leads WHERE name = 'ZZAUTO four'));

SELECT pg_temp.check('a state nobody sells in stays unassigned',
       '', pg_temp.owners('ZZAUTO five'));

SELECT pg_temp.check('a lead with no state at all is untouched',
       '', pg_temp.owners('ZZAUTO six'));

-- correcting the state later picks up a lead nobody holds ...
UPDATE leads SET state_id = state_id_for('Kerala') WHERE name = 'ZZAUTO four';
SELECT pg_temp.check('fixing the state assigns it',
       'ZZAUTO Rep Kerala', pg_temp.owners('ZZAUTO four'));

-- ... but never takes one away from whoever is already working it
UPDATE leads SET state_id = state_id_for('Karnataka') WHERE name = 'ZZAUTO four';
SELECT pg_temp.check('an existing owner is never overruled',
       'ZZAUTO Rep Kerala', pg_temp.owners('ZZAUTO four'));

-- the rule has to survive the schema being applied again, which every deploy does
UPDATE leads SET state_id = state_id WHERE name LIKE 'ZZAUTO%' AND state_id IS NOT NULL;
SELECT pg_temp.check('re-applying the rule changes nothing',
       'ZZAUTO Rep Karnataka', pg_temp.owners('ZZAUTO one'));
SELECT pg_temp.check('and adds no second owner row', '1',
       (SELECT count(*)::text FROM lead_owners lo JOIN leads l ON l.id = lo.lead_id
         WHERE l.name = 'ZZAUTO one'));
SELECT pg_temp.check('and adds no second note', '1',
       (SELECT count(*)::text FROM lead_notes n JOIN leads l ON l.id = n.lead_id
         WHERE l.name = 'ZZAUTO one' AND n.kind = 'assign'));

SELECT CASE WHEN ok THEN 'ok' ELSE 'FAIL' END || '|' || label FROM result ORDER BY ctid;

ROLLBACK;
SQL

OUT=$(psql "$DB" -At -F'|' -v ON_ERROR_STOP=1 -f "$SQLFILE")
rc=$?
if [ $rc -ne 0 ]; then echo "$OUT"; echo "the test script itself failed"; exit 1; fi

PASS=0; FAIL=0
while IFS= read -r line; do
  case "$line" in
    ok\|*)   PASS=$((PASS+1)) ;;
    FAIL\|*) FAIL=$((FAIL+1)); echo "  FAIL: ${line#FAIL|}" ;;
  esac
done <<< "$OUT"

echo
if [ "$FAIL" -eq 0 ]; then echo "all $PASS checks passed"; else echo "$FAIL of $((PASS+FAIL)) checks FAILED"; exit 1; fi
