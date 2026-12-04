#!/usr/bin/env bash
# Referral leads added from the sales app: the referrer is captured, offered
# back, kept through an edit, and cleared when the lead stops being a referral.
#
#   bash tests/app-referrals.sh
#
# Needs the local servers running. Creates its own sales user, leads and
# referrers, all marked, and removes only those at the end.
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
MARK="ZZAPPREF$$"
REP_PHONE="90000$(printf '%05d' $((RANDOM % 100000)))"
REP_PW='app-referral-test-7j2'
# A mobile nobody real has, so matching an existing referrer cannot collide
# with a live row.
NUM1="+91 90000 2$(printf '%04d' $((RANDOM % 10000)))"
TAIL1=$(printf '%s' "$NUM1" | tr -cd '0-9' | tail -c 10)

pass=0; fails=()
ok()  { pass=$((pass+1)); printf "  PASS  %s\n" "$1"; }
bad() { fails+=("$1"); printf "  FAIL  %s\n     %s\n" "$1" "${2:-}"; }
say() { printf "\n== %s\n" "$1"; }
q()   { psql "$DB" -At -c "$1"; }

TOKEN=""
cleanup() {
  say "clearing up"
  q "delete from lead_notes where lead_id in (select id from leads where name like '$MARK%')" >/dev/null
  q "delete from leads where name like '$MARK%'" >/dev/null
  q "delete from referrers where name like '$MARK%'" >/dev/null
  q "delete from user_states where user_id in (select id from users where name like '$MARK%')" >/dev/null
  q "delete from users where name like '$MARK%'" >/dev/null
  rm -f "$JAR" "$BODY"
  printf "  test user, leads and referrers removed\n"
}
trap cleanup EXIT

# The app API is token-authenticated, so there is no cookie and no CSRF header.
acall() {  # method, path, json -> prints the HTTP code, body lands in $BODY
  curl -s -o "$BODY" -w "%{http_code}" --max-time 10 \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    -X "$1" "$APP$2" --data-binary "${3:-}"
}
aget() {  # path -> body in $BODY, code printed
  curl -s -o "$BODY" -w "%{http_code}" --max-time 10 \
    -H "Authorization: Bearer $TOKEN" "$APP$1"
}
body() { cat "$BODY"; }
# One expression over the parsed last response.
field() { python3 -I -c "
import json
try: d=json.load(open('$BODY'))
except Exception: print('ERR-PARSE'); raise SystemExit
try: print($1)
except Exception as e: print('ERR:'+type(e).__name__)"; }

say "a sales account to add leads from"
code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 -c "$JAR" -X POST "$WEB/login" \
  -H "Content-Type: application/json" -H "X-Requested-With: visbot-admin" \
  --data-binary "$(printf '{"identifier":"%s","password":"%s"}' "$ADMIN_U" "$ADMIN_P")")
[ "$code" = "200" ] && ok "signed in to the panel" || { bad "signed in to the panel" "HTTP $code"; exit 1; }

made=$(curl -s --max-time 10 -b "$JAR" -X POST "$WEB/users" \
  -H "Content-Type: application/json" -H "X-Requested-With: visbot-admin" \
  --data-binary "$(printf '{"name":"%s Rep","phone":"%s","role":"sales","password":"%s","must_change_password":false}' \
    "$MARK" "$REP_PHONE" "$REP_PW")")
TOKEN=$(curl -s --max-time 10 -X POST "$APP/login" -H "Content-Type: application/json" \
  --data-binary "$(printf '{"identifier":"%s","password":"%s"}' "$REP_PHONE" "$REP_PW")" \
  | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[ -n "$TOKEN" ] && ok "the rep signed in to the app" || { bad "the rep signed in" "$made"; exit 1; }

# ---------------------------------------------------------------------------
say "bootstrap says how a fee can be agreed"
aget /bootstrap >/dev/null
got=$(field '" ".join(k["key"] for k in d["data"]["referral_kinds"])')
[ "$got" = "percent flat" ] && ok "percent and flat, in that order" || bad "the fee kinds are there" "got '$got'"

# ---------------------------------------------------------------------------
say "a referral lead added from the app captures who referred it"
code=$(acall POST /leads "$(printf '{"name":"%s first","phone":"9000091001","source":"referral","referrer_name":"%s Suresh","referrer_phone":"%s","referral_kind":"percent","referral_value":"5"}' "$MARK" "$MARK" "$NUM1")")
[ "$code" = "200" ] && ok "the lead saved" || bad "the lead saved" "HTTP $code $(body)"
LEAD1=$(field 'd["data"]["id"]')

n=$(q "select count(*) from referrers where name = '$MARK Suresh'")
[ "$n" = "1" ] && ok "a referrer row was created" || bad "a referrer row was created" "got $n"

aget "/leads/$LEAD1" >/dev/null
got=$(field 'd["data"]["lead"]["referrer_name"]')
[ "$got" = "$MARK Suresh" ] && ok "the lead reads back the referrer's name" || bad "the referrer's name reads back" "got '$got'"
got=$(field 'd["data"]["lead"]["referrer_phone"]')
[ "${got//[^0-9]/}" = "${NUM1//[^0-9]/}" ] && ok "and their mobile" || bad "and their mobile" "got '$got'"
got=$(field 'str(d["data"]["lead"]["referral_kind"]) + " " + str(d["data"]["lead"]["referral_value"])')
case "$got" in
  "percent 5"*) ok "and the fee, as a percentage ($got)" ;;
  *)            bad "and the fee, as a percentage" "got '$got'" ;;
esac

say "the lead list carries it too, so a rep sees it without opening the lead"
aget "/leads?q=$MARK%20first" >/dev/null
got=$(field 'd["data"][0]["referrer_name"]')
[ "$got" = "$MARK Suresh" ] && ok "the row names the referrer" || bad "the row names the referrer" "got '$got'"

# ---------------------------------------------------------------------------
say "the referrers already on file are offered to the form"
aget /referrers >/dev/null
got=$(field 'str(any(r["name"] == "'"$MARK"' Suresh" for r in d["data"]))')
[ "$got" = "True" ] && ok "the new referrer is in the list" || bad "the new referrer is in the list" "$(body | head -c 200)"
got=$(field 'str(sorted(d["data"][0].keys()))')
[ "$got" = "['id', 'name', 'phone']" ] && ok "with just the three columns the box needs" || bad "only id, name and phone" "got '$got'"

say "a second lead from the same person reuses the referrer"
code=$(acall POST /leads "$(printf '{"name":"%s second","phone":"9000091002","source":"referral","referrer_name":"%s Suresh Kumar","referrer_phone":"0%s","referral_kind":"flat","referral_value":"2500"}' "$MARK" "$MARK" "$TAIL1")")
[ "$code" = "200" ] && ok "the second lead saved" || bad "the second lead saved" "HTTP $code $(body)"
LEAD2=$(field 'd["data"]["id"]')
n=$(q "select count(*) from referrers where right(regexp_replace(coalesce(phone,''),'\D','','g'),10) = '$TAIL1'")
[ "$n" = "1" ] && ok "still one referrer, not two" || bad "still one referrer, not two" "got $n"
aget "/leads/$LEAD2" >/dev/null
got=$(field 'd["data"]["lead"]["referral_kind"]')
[ "$got" = "flat" ] && ok "the second lead has its own flat fee" || bad "the second lead has its own fee" "got '$got'"

# ---------------------------------------------------------------------------
say "a fee that cannot be stored honestly is refused, and nothing is saved"
before=$(q "select count(*) from referrers")
code=$(acall POST /leads "$(printf '{"name":"%s bad1","phone":"9000091003","source":"referral","referrer_name":"%s Nobody","referral_kind":"percent","referral_value":"101"}' "$MARK" "$MARK")")
[ "$code" = "400" ] && ok "over 100% is refused" || bad "over 100% is refused" "HTTP $code $(body)"
code=$(acall POST /leads "$(printf '{"name":"%s bad2","phone":"9000091004","source":"referral","referrer_name":"%s Nobody","referral_value":"5"}' "$MARK" "$MARK")")
[ "$code" = "400" ] && ok "an amount with no kind is refused" || bad "an amount with no kind is refused" "HTTP $code $(body)"
code=$(acall POST /leads "$(printf '{"name":"%s bad3","phone":"9000091005","source":"referral","referrer_phone":"9000091099"}' "$MARK")")
[ "$code" = "400" ] && ok "a referral with no name is refused" || bad "a referral with no name is refused" "HTTP $code $(body)"
after=$(q "select count(*) from referrers")
[ "$before" = "$after" ] && ok "no referrer was left behind by a refused lead" || bad "no referrer left behind" "$before then $after"
n=$(q "select count(*) from leads where name like '$MARK bad%'")
[ "$n" = "0" ] && ok "and no lead either" || bad "and no lead either" "got $n"

say "a fee may be left unagreed"
code=$(acall POST /leads "$(printf '{"name":"%s nofee","phone":"9000091006","source":"referral","referrer_name":"%s Later"}' "$MARK" "$MARK")")
[ "$code" = "200" ] && ok "a referral with no fee saved" || bad "a referral with no fee saved" "HTTP $code $(body)"
LEAD3=$(field 'd["data"]["id"]')
aget "/leads/$LEAD3" >/dev/null
got=$(field 'str(d["data"]["lead"]["referral_kind"]) + "/" + str(d["data"]["lead"]["referral_value"])')
[ "$got" = "None/None" ] && ok "with the fee columns left empty" || bad "the fee columns are empty" "got '$got'"
got=$(field 'str(d["data"]["lead"]["referrer_name"])')
[ "$got" = "$MARK Later" ] && ok "but the referrer still recorded" || bad "the referrer is recorded" "got '$got'"

# ---------------------------------------------------------------------------
say "editing a lead leaves the referral alone unless it is sent"
code=$(acall PUT "/leads/$LEAD1" '{"city":"Tiruppur"}')
[ "$code" = "200" ] && ok "a one-field edit saved" || bad "a one-field edit saved" "HTTP $code $(body)"
aget "/leads/$LEAD1" >/dev/null
got=$(field 'str(d["data"]["lead"]["referrer_name"]) + " " + str(d["data"]["lead"]["referral_value"])')
case "$got" in
  "$MARK Suresh 5"*) ok "the referrer and the fee survived it" ;;
  *)                 bad "the referrer and the fee survived" "got '$got'" ;;
esac

say "the fee can be changed from the app"
code=$(acall PUT "/leads/$LEAD1" "$(printf '{"source":"referral","referrer_name":"%s Suresh","referral_kind":"flat","referral_value":"7500"}' "$MARK")")
[ "$code" = "200" ] && ok "a flat fee replaced the percentage" || bad "a flat fee replaced the percentage" "HTTP $code $(body)"
aget "/leads/$LEAD1" >/dev/null
got=$(field 'str(d["data"]["lead"]["referral_kind"]) + " " + str(int(float(d["data"]["lead"]["referral_value"])))')
[ "$got" = "flat 7500" ] && ok "and reads back as a flat 7500" || bad "reads back as flat 7500" "got '$got'"

say "setting the fee back to not agreed clears the figure"
code=$(acall PUT "/leads/$LEAD1" "$(printf '{"source":"referral","referrer_name":"%s Suresh","referral_kind":"","referral_value":""}' "$MARK")")
[ "$code" = "200" ] && ok "the edit saved" || bad "unagreeing the fee saved" "HTTP $code $(body)"
aget "/leads/$LEAD1" >/dev/null
got=$(field 'str(d["data"]["lead"]["referral_kind"]) + "/" + str(d["data"]["lead"]["referral_value"])')
[ "$got" = "None/None" ] && ok "no figure left on the lead" || bad "no figure left on the lead" "got '$got'"
got=$(field 'str(d["data"]["lead"]["referrer_name"])')
[ "$got" = "$MARK Suresh" ] && ok "the referrer is still named" || bad "the referrer is still named" "got '$got'"

# ---------------------------------------------------------------------------
say "moving the lead off Referral stops it owing a commission"
code=$(acall PUT "/leads/$LEAD2" '{"source":"phone"}')
[ "$code" = "200" ] && ok "the source changed" || bad "the source changed" "HTTP $code $(body)"
aget "/leads/$LEAD2" >/dev/null
got=$(field 'str(d["data"]["lead"]["referrer_id"]) + "/" + str(d["data"]["lead"]["referral_kind"]) + "/" + str(d["data"]["lead"]["referral_value"])')
[ "$got" = "None/None/None" ] && ok "the referral was cleared with it" || bad "the referral was cleared" "got '$got'"
n=$(q "select count(*) from referrers where name = '$MARK Suresh'")
[ "$n" = "1" ] && ok "the referrer themselves is untouched" || bad "the referrer is untouched" "got $n"

say "and a lead can become a referral later"
code=$(acall PUT "/leads/$LEAD2" "$(printf '{"source":"referral","referrer_name":"%s Suresh","referral_kind":"percent","referral_value":"2.5"}' "$MARK")")
[ "$code" = "200" ] && ok "switching it back saved" || bad "switching it back saved" "HTTP $code $(body)"
aget "/leads/$LEAD2" >/dev/null
got=$(field 'str(d["data"]["lead"]["referrer_name"]) + " " + str(d["data"]["lead"]["referral_value"])')
case "$got" in
  "$MARK Suresh 2.5"*) ok "the fee is back, against the same referrer ($got)" ;;
  *)                   bad "the fee is back against the same referrer" "got '$got'" ;;
esac
a=$(q "select referrer_id from leads where id = $LEAD1")
b=$(q "select referrer_id from leads where id = $LEAD2")
[ "$a" = "$b" ] && ok "and it is the one referrer, not a new row" || bad "one referrer, not a new row" "$a vs $b"

say "a refused edit changes nothing"
code=$(acall PUT "/leads/$LEAD2" "$(printf '{"source":"referral","referrer_name":"%s Suresh","referral_kind":"percent","referral_value":"250"}' "$MARK")")
[ "$code" = "400" ] && ok "250% is refused" || bad "250%% is refused" "HTTP $code $(body)"
aget "/leads/$LEAD2" >/dev/null
got=$(field 'str(d["data"]["lead"]["referral_value"])')
case "$got" in
  2.5*) ok "the fee on file is still 2.5" ;;
  *)    bad "the fee on file is unchanged" "got '$got'" ;;
esac

say "the panel and the app see the same referrer"
seen=$(curl -s --max-time 10 -b "$JAR" "$WEB/referrers?q=$MARK" | python3 -I -c "
import json,sys
d = json.load(sys.stdin)
r = [x for x in d['data'] if x['name'] == '$MARK Suresh']
print(str(r[0]['lead_count']) if r else 'missing')")
[ "$seen" = "2" ] && ok "the panel counts both of their leads" || bad "the panel counts both leads" "got '$seen'"

# ---------------------------------------------------------------------------
printf "\n%s checks passed" "$pass"
if [ ${#fails[@]} -eq 0 ]; then printf ", none failed\n"; exit 0; fi
printf ", %s FAILED:\n" "${#fails[@]}"
for f in "${fails[@]}"; do printf "  - %s\n" "$f"; done
exit 1
