#!/usr/bin/env bash
# A lead handed to several sales people at once, and the follow-ups the panel
# counts in its header.
#
#   bash tests/assignees.sh
#
# Needs the local servers running. Creates its own sales users and leads, all
# marked, and removes only those at the end.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# A value out of a .env file. dotenv strips surrounding quotes, so this has to
# as well: a password containing a '#' must be quoted in the file, and without
# this the quotes arrive as part of the password.
envval() { grep -E "^$2=" "$1" | cut -d= -f2- | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"; }

DB=$(envval "$DIR/server/.env" DATABASE_URL)
ADMIN_U=$(envval "$DIR/server/.env" ADMIN_USER)
ADMIN_P=$(envval "$DIR/server/.env" ADMIN_PASSWORD)
: "${ADMIN_U:=admin}"; : "${ADMIN_P:=visbot@123}"

WEB="${VISBOT_ADMIN:-http://127.0.0.1:9002}/api/admin"
APP="${VISBOT_BACKEND:-http://127.0.0.1:9001}/api/app"
JAR=$(mktemp); BODY=$(mktemp)
MARK="ZZWHO$$"
PW='assignees-test-6m3'
P1="90000$(printf '%05d' $((RANDOM % 100000)))"
P2="90001$(printf '%05d' $((RANDOM % 100000)))"
P3="90002$(printf '%05d' $((RANDOM % 100000)))"

pass=0; fails=()
ok()  { pass=$((pass+1)); printf "  PASS  %s\n" "$1"; }
bad() { fails+=("$1"); printf "  FAIL  %s\n     %s\n" "$1" "${2:-}"; }
say() { printf "\n== %s\n" "$1"; }
q()   { psql "$DB" -At -c "$1"; }

cleanup() {
  say "clearing up"
  q "delete from lead_notes where lead_id in (select id from leads where name like '$MARK%')" >/dev/null
  q "delete from leads where name like '$MARK%'" >/dev/null
  q "delete from user_states where user_id in (select id from users where name like '$MARK%')" >/dev/null
  q "delete from users where name like '$MARK%'" >/dev/null
  rm -f "$JAR" "$BODY"
  printf "  test users and leads removed\n"
}
trap cleanup EXIT

XRW='X-Requested-With: visbot-admin'
# The panel: cookie plus the header that closes the CSRF gap.
wp() {  # method, path, json
  curl -s -o "$BODY" -w "%{http_code}" --max-time 10 -b "$JAR" \
    -X "$1" "$WEB$2" -H "Content-Type: application/json" -H "$XRW" --data-binary "${3:-}"
}
wg() { curl -s -o "$BODY" -w "%{http_code}" --max-time 10 -b "$JAR" "$WEB$1"; }
body() { cat "$BODY"; }
field() { python3 -I -c "
import json
try: d=json.load(open('$BODY'))
except Exception: print('ERR-PARSE'); raise SystemExit
try: print($1)
except Exception as e: print('ERR:'+type(e).__name__)"; }

# The sales app: a bearer token, no cookie.
ag() {  # token, path
  curl -s -o "$BODY" -w "%{http_code}" --max-time 10 -H "Authorization: Bearer $1" "$APP$2";
}
ap() {  # token, method, path, json
  curl -s -o "$BODY" -w "%{http_code}" --max-time 10 -H "Authorization: Bearer $1" \
    -H "Content-Type: application/json" -X "$2" "$APP$3" --data-binary "${4:-}";
}
applogin() {
  curl -s --max-time 10 -X POST "$APP/login" -H "Content-Type: application/json" \
    --data-binary "$(printf '{"identifier":"%s","password":"%s"}' "$1" "$PW")" \
    | sed -n 's/.*"token":"\([^"]*\)".*/\1/p';
}

say "signing in and making a small sales team"
code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 -c "$JAR" -X POST "$WEB/login" \
  -H "Content-Type: application/json" -H "$XRW" \
  --data-binary "$(printf '{"identifier":"%s","password":"%s"}' "$ADMIN_U" "$ADMIN_P")")
[ "$code" = "200" ] && ok "signed in to the panel" || { bad "signed in" "HTTP $code"; exit 1; }

mkuser() {  # name suffix, phone
  wp POST /users "$(printf '{"name":"%s %s","phone":"%s","role":"sales","password":"%s","must_change_password":false}' \
    "$MARK" "$1" "$2" "$PW")" >/dev/null
  field 'd["data"]["id"]'
}
U1=$(mkuser Aruna "$P1")
U2=$(mkuser Bala "$P2")
U3=$(mkuser Chandra "$P3")
[ -n "$U1" ] && [ -n "$U2" ] && [ -n "$U3" ] && ok "three sales accounts created ($U1 $U2 $U3)" \
  || { bad "three sales accounts" "$U1 $U2 $U3"; exit 1; }

# ---------------------------------------------------------------------------
say "a lead can be created with two people on it"
code=$(wp POST /leads "$(printf '{"name":"%s shared","phone":"9000071001","source":"phone","owner_user_ids":[%s,%s]}' \
  "$MARK" "$U1" "$U2")")
[ "$code" = "200" ] && ok "the lead saved" || bad "the lead saved" "HTTP $code $(body)"
L1=$(field 'd["data"]["id"]')
got=$(field 'len(d["data"]["assignees"])')
[ "$got" = "2" ] && ok "both come back on the answer" || bad "both on the answer" "got $got"

n=$(q "select count(*) from lead_owners where lead_id = $L1")
[ "$n" = "2" ] && ok "two rows in lead_owners" || bad "two rows in lead_owners" "got $n"

say "the old single-owner columns are kept in step"
got=$(q "select owner from leads where id = $L1")
[ "$got" = "$MARK Aruna, $MARK Bala" ] && ok "owner reads both names, in order" || bad "owner reads both names" "got '$got'"
got=$(q "select owner_user_id from leads where id = $L1")
[ "$got" = "$U1" ] && ok "owner_user_id points at the first of them" || bad "owner_user_id is the first" "got '$got'"

say "the lead reads back with everyone on it"
wg "/leads/$L1" >/dev/null
got=$(field '" ".join(str(u["id"]) for u in d["data"]["lead"]["assignees"])')
[ "$got" = "$U1 $U2" ] && ok "the detail names both" || bad "the detail names both" "got '$got'"
got=$(field '" ".join(str(i) for i in d["data"]["lead"]["assignee_ids"])')
[ "$got" = "$U1 $U2" ] && ok "and gives their ids for the form" || bad "assignee_ids" "got '$got'"
got=$(field 'str(any(n["kind"] == "assign" for n in d["data"]["notes"]))')
[ "$got" = "True" ] && ok "the hand-over is in the activity log" || bad "the hand-over is logged" "got '$got'"

say "the list carries them too"
wg "/leads?q=$MARK%20shared" >/dev/null
got=$(field 'len(d["data"][0]["assignees"])')
[ "$got" = "2" ] && ok "the row names both" || bad "the row names both" "got $got"

# ---------------------------------------------------------------------------
say "both of them see it in the sales app, and nobody else does"
T1=$(applogin "$P1"); T2=$(applogin "$P2"); T3=$(applogin "$P3")
[ -n "$T1" ] && [ -n "$T2" ] && [ -n "$T3" ] && ok "all three signed in" || bad "all three signed in" ""

ag "$T1" "/leads?q=$MARK" >/dev/null
got=$(field 'str(any(l["id"] == '"$L1"' for l in d["data"]))')
[ "$got" = "True" ] && ok "Aruna sees it" || bad "Aruna sees it" "$(body | head -c 160)"
ag "$T2" "/leads?q=$MARK" >/dev/null
got=$(field 'str(any(l["id"] == '"$L1"' for l in d["data"]))')
[ "$got" = "True" ] && ok "Bala sees it as well" || bad "Bala sees it" "$(body | head -c 160)"
ag "$T3" "/leads?q=$MARK" >/dev/null
got=$(field 'str(any(l["id"] == '"$L1"' for l in d["data"]))')
[ "$got" = "False" ] && ok "Chandra does not" || bad "Chandra does not see it" "$(body | head -c 160)"

code=$(ag "$T3" "/leads/$L1")
[ "$code" = "404" ] && ok "nor can she open it by id" || bad "she cannot open it by id" "HTTP $code"

say "a rep editing their own lead does not hand it away"
code=$(ap "$T1" PUT "/leads/$L1" '{"city":"Erode"}')
[ "$code" = "200" ] && ok "Aruna saved a one-field edit" || bad "Aruna saved an edit" "HTTP $code $(body)"
n=$(q "select count(*) from lead_owners where lead_id = $L1")
[ "$n" = "2" ] && ok "both are still on it" || bad "both still on it" "got $n"

# ---------------------------------------------------------------------------
say "the hand-over call takes a list"
code=$(wp POST "/leads/$L1/assign" "$(printf '{"owner_user_ids":[%s]}' "$U3")")
[ "$code" = "200" ] && ok "handed to one person" || bad "handed to one person" "HTTP $code $(body)"
got=$(q "select owner from leads where id = $L1")
[ "$got" = "$MARK Chandra" ] && ok "only she is named now" || bad "only she is named" "got '$got'"
n=$(q "select count(*) from lead_owners where lead_id = $L1")
[ "$n" = "1" ] && ok "one row left in lead_owners" || bad "one row left" "got $n"
ag "$T1" "/leads/$L1" >/dev/null
code=$(ag "$T1" "/leads/$L1")
[ "$code" = "404" ] && ok "Aruna has lost sight of it" || bad "Aruna lost sight of it" "HTTP $code"

say "and it can be given back to nobody"
code=$(wp POST "/leads/$L1/assign" '{"owner_user_ids":[]}')
[ "$code" = "200" ] && ok "taken off everybody" || bad "taken off everybody" "HTTP $code $(body)"
got=$(q "select coalesce(owner,'(null)') || ' ' || coalesce(owner_user_id::text,'(null)') from leads where id = $L1")
[ "$got" = "(null) (null)" ] && ok "both columns cleared" || bad "both columns cleared" "got '$got'"

say "an account that has gone is refused rather than half-saved"
code=$(wp POST "/leads/$L1/assign" '{"owner_user_ids":[999999]}')
[ "$code" = "400" ] && ok "an unknown id is refused" || bad "an unknown id is refused" "HTTP $code $(body)"

# ---------------------------------------------------------------------------
say "an older caller sending one owner_user_id still works"
code=$(wp PUT "/leads/$L1" "$(printf '{"name":"%s shared","source":"phone","owner_user_id":%s}' "$MARK" "$U2")")
[ "$code" = "200" ] && ok "the single-id form is accepted" || bad "single-id form accepted" "HTTP $code $(body)"
got=$(q "select owner from leads where id = $L1")
[ "$got" = "$MARK Bala" ] && ok "and names that one person" || bad "names that one person" "got '$got'"

say "an edit that says nothing about it leaves the assignment alone"
code=$(wp PUT "/leads/$L1" "$(printf '{"name":"%s shared","source":"phone","city":"Salem"}' "$MARK")")
[ "$code" = "200" ] && ok "the lead saved" || bad "the silent edit saved" "HTTP $code $(body)"
got=$(q "select owner from leads where id = $L1")
[ "$got" = "$MARK Bala" ] && ok "Bala still has it" || bad "Bala still has it" "got '$got'"

say "a typed-in owner is kept while nobody real holds the lead"
code=$(wp POST /leads "$(printf '{"name":"%s typed","phone":"9000071002","source":"phone","owner":"Ravi (by phone)"}' "$MARK")")
[ "$code" = "200" ] && ok "a lead with a typed owner saved" || bad "typed owner saved" "HTTP $code $(body)"
L2=$(field 'd["data"]["id"]')
got=$(q "select owner from leads where id = $L2")
[ "$got" = "Ravi (by phone)" ] && ok "the typed name is on the lead" || bad "typed name on the lead" "got '$got'"
n=$(q "select count(*) from lead_owners where lead_id = $L2")
[ "$n" = "0" ] && ok "with nobody assigned" || bad "nobody assigned" "got $n"

# ---------------------------------------------------------------------------
say "the list can be filtered by who holds the lead"
wp POST "/leads/$L1/assign" "$(printf '{"owner_user_ids":[%s,%s]}' "$U1" "$U2")" >/dev/null
wg "/leads?owner=$U1" >/dev/null
got=$(field 'str(any(l["id"] == '"$L1"' for l in d["data"]))')
[ "$got" = "True" ] && ok "Aruna's leads include it" || bad "Aruna's leads include it" "got '$got'"
wg "/leads?owner=$U3" >/dev/null
got=$(field 'str(any(l["id"] == '"$L1"' for l in d["data"]))')
[ "$got" = "False" ] && ok "Chandra's do not" || bad "Chandra's do not" "got '$got'"
wg "/leads?owner=none&q=$MARK" >/dev/null
got=$(field 'str(sorted(l["name"] for l in d["data"]))')
[ "$got" = "['$MARK typed']" ] && ok "nobody's leads are the unassigned ones" || bad "nobody's leads" "got '$got'"

# ---------------------------------------------------------------------------
say "the follow-ups feed buckets by when they are due"
# Yesterday, today and the day after tomorrow, in Indian time.
TODAY=$(q "select (now() at time zone 'Asia/Kolkata')::date")
YDAY=$(q "select ((now() at time zone 'Asia/Kolkata')::date - 1)")
SOON=$(q "select ((now() at time zone 'Asia/Kolkata')::date + 2)")
FAR=$(q "select ((now() at time zone 'Asia/Kolkata')::date + 30)")

mklead() {  # name, followup date, status
  wp POST /leads "$(printf '{"name":"%s %s","phone":"9000071%03d","source":"phone","next_followup":"%s","status":"%s","owner_user_ids":[%s]}' \
    "$MARK" "$1" "$RANDOM" "$2" "$3" "$U1")" >/dev/null
  field 'd["data"]["id"]'
}
LATE=$(mklead late "$YDAY" new)
NOW=$(mklead duetoday "$TODAY" quoted)
NEXT=$(mklead duesoon "$SOON" new)
FARL=$(mklead duefar "$FAR" new)
WON=$(mklead wonone "$YDAY" won)

wg /followups >/dev/null
got=$(field 'str(any(l["id"] == '"$LATE"' for l in d["data"]["late"]))')
[ "$got" = "True" ] && ok "yesterday's is late" || bad "yesterday's is late" "got '$got'"
got=$(field 'str(any(l["id"] == '"$NOW"' for l in d["data"]["today"]))')
[ "$got" = "True" ] && ok "today's is today" || bad "today's is today" "got '$got'"
got=$(field 'str(any(l["id"] == '"$NEXT"' for l in d["data"]["soon"]))')
[ "$got" = "True" ] && ok "the one in two days is soon" || bad "two days is soon" "got '$got'"
got=$(field 'str(any(l["id"] == '"$FARL"' for b in ("late","today","soon") for l in d["data"][b]))')
[ "$got" = "False" ] && ok "a month away is not listed at all" || bad "a month away is left out" "got '$got'"
got=$(field 'str(any(l["id"] == '"$WON"' for b in ("late","today","soon") for l in d["data"][b]))')
[ "$got" = "False" ] && ok "a won lead is not chased" || bad "a won lead is not chased" "got '$got'"

say "the count is what is due now, not what is coming"
wg /followups >/dev/null
got=$(field 'str(d["counts"]["due"] == len(d["data"]["late"]) + len(d["data"]["today"]))')
[ "$got" = "True" ] && ok "due counts late plus today" || bad "due counts late plus today" "got '$got'"
got=$(field 'str(d["counts"]["soon"] == len(d["data"]["soon"]))')
[ "$got" = "True" ] && ok "and soon is counted separately" || bad "soon counted separately" "got '$got'"
got=$(field 'str(d["soon_days"])')
[ "$got" = "3" ] && ok "the window is three days" || bad "the window is three days" "got '$got'"

say "each row says who is on it, so the office knows whose call it is"
wg /followups >/dev/null
got=$(field 'str([u["name"] for u in next(l for l in d["data"]["late"] if l["id"] == '"$LATE"')["assignees"]])')
[ "$got" = "['$MARK Aruna']" ] && ok "the late one is Aruna's" || bad "the late one is Aruna's" "got '$got'"

say "and it can be narrowed to one person"
wg "/followups?owner=$U3" >/dev/null
got=$(field 'str(d["counts"]["due"])')
[ "$got" = "0" ] && ok "Chandra has nothing due" || bad "Chandra has nothing due" "got '$got'"
wg "/followups?owner=$U1" >/dev/null
got=$(field 'str(d["counts"]["due"] >= 2)')
[ "$got" = "True" ] && ok "Aruna has hers" || bad "Aruna has hers" "got '$got'"

say "the oldest promise is first in the list"
wg /followups >/dev/null
got=$(field 'str(d["data"]["late"] == sorted(d["data"]["late"], key=lambda l: l["next_followup"]))')
[ "$got" = "True" ] && ok "late leads are oldest first" || bad "oldest first" "got '$got'"

# ---------------------------------------------------------------------------
say "removing a user leaves the leads they shared reading correctly"
wp POST "/leads/$L1/assign" "$(printf '{"owner_user_ids":[%s,%s]}' "$U1" "$U2")" >/dev/null
code=$(curl -s -o "$BODY" -w "%{http_code}" --max-time 10 -b "$JAR" -X DELETE \
  -H "$XRW" "$WEB/users/$U2")
[ "$code" = "200" ] && ok "Bala's account was removed" || bad "Bala removed" "HTTP $code $(body)"
n=$(q "select count(*) from lead_owners where lead_id = $L1")
[ "$n" = "1" ] && ok "her assignment went with her" || bad "her assignment went" "got $n"
got=$(q "select owner from leads where id = $L1")
[ "$got" = "$MARK Aruna" ] && ok "and the lead now reads as Aruna's alone" || bad "lead reads as Aruna's" "got '$got'"
got=$(q "select owner_user_id from leads where id = $L1")
[ "$got" = "$U1" ] && ok "with her as the first assignee" || bad "first assignee" "got '$got'"

# ---------------------------------------------------------------------------
printf "\n%s checks passed" "$pass"
if [ ${#fails[@]} -eq 0 ]; then printf ", none failed\n"; exit 0; fi
printf ", %s FAILED:\n" "${#fails[@]}"
for f in "${fails[@]}"; do printf "  - %s\n" "$f"; done
exit 1
