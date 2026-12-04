// Who a lead belongs to. A lead can be handed to several sales people at once.
//
// `lead_owners` is the truth. The two older columns on the lead are kept in
// step by every write here:
//
//   leads.owner_user_id   the first assignee by name, for anything that still
//                         reads a single id
//   leads.owner           all their names, "Guna, Ravi", which is what the CSV
//                         export and the older server-rendered pages show
//
// Every write that goes through the panel's API and the sales app goes through
// here, so those two columns cannot drift. The one exception is the older
// server-rendered page at /admin, whose lead form still saves a typed-in owner
// name; it re-reads the names from here afterwards.
const db = require("./db");
const U = require("./users");

// Ids out of a submitted form or a JSON body. The panel sends a list; an older
// build of the sales app sends one `owner_user_id`, and a browser form that
// repeats one field sends a comma-joined string. All three are read.
function idsIn(body) {
  const b = body || {};
  let raw = b.owner_user_ids;
  if (raw === undefined || raw === null || raw === "") {
    raw = b.owner_user_id;
  }
  if (raw === undefined || raw === null || raw === "") return [];
  const list = Array.isArray(raw) ? raw : String(raw).split(",");
  const out = [];
  for (const v of list) {
    const s = String(v == null ? "" : v).trim();
    if (!/^\d+$/.test(s)) continue;
    const n = Number(s);
    if (!out.includes(n)) out.push(n);
  }
  return out;
}

// True when the request said anything at all about who holds the lead. An edit
// that is silent on the subject must leave the assignees alone rather than
// clear them, so the sales app can keep sending a single changed field.
function mentioned(body) {
  const b = body || {};
  return b.owner_user_ids !== undefined || b.owner_user_id !== undefined;
}

// The ids that are real, active accounts, ordered by name so "the first
// assignee" means the same thing on every page and in every list.
async function resolve(ids) {
  if (!ids.length) return [];
  const { rows } = await db.query(
    `SELECT id, name, role FROM users WHERE active AND id = ANY($1::int[]) ORDER BY name, id`,
    [ids]);
  return rows;
}

const namesOf = (people) => people.map((p) => p.name).join(", ");

// Everyone on one lead.
async function forLead(leadId) {
  const { rows } = await db.query(
    `SELECT u.id, u.name, u.role, u.active, lo.assigned_at
       FROM lead_owners lo JOIN users u ON u.id = lo.user_id
      WHERE lo.lead_id = $1
      ORDER BY u.name, u.id`, [leadId]);
  return rows;
}

// Everyone on a page of leads, as { leadId: [people] }. One query for the whole
// page rather than one per row.
async function forLeads(leadIds) {
  const out = {};
  for (const id of leadIds) out[id] = [];
  if (!leadIds.length) return out;
  const { rows } = await db.query(
    `SELECT lo.lead_id, u.id, u.name, u.role
       FROM lead_owners lo JOIN users u ON u.id = lo.user_id
      WHERE lo.lead_id = ANY($1::int[])
      ORDER BY u.name, u.id`, [leadIds]);
  for (const r of rows) {
    (out[r.lead_id] = out[r.lead_id] || []).push({ id: r.id, name: r.name, role: r.role });
  }
  return out;
}

// Replaces who holds a lead, and writes the two older columns to match.
//
// `freeText` is the typed-in owner name from the old single text field: it is
// kept only while nobody real is assigned, so a lead that came in with
// "Ravi (phone)" on it does not lose that note the first time it is saved.
async function setFor(leadId, ids, { by = null, freeText = "" } = {}) {
  const people = await resolve(ids);
  const keep = people.map((p) => p.id);

  const before = await forLead(leadId);

  if (keep.length) {
    await db.query(
      `DELETE FROM lead_owners WHERE lead_id = $1 AND user_id <> ALL($2::int[])`,
      [leadId, keep]);
    // One statement for the whole list: unnest pairs each id with the same
    // lead, and the primary key makes a repeat assignment a no-op.
    await db.query(
      `INSERT INTO lead_owners (lead_id, user_id, assigned_by)
       SELECT $1, u, $3 FROM unnest($2::int[]) AS u
       ON CONFLICT (lead_id, user_id) DO NOTHING`,
      [leadId, keep, by]);
  } else {
    await db.query("DELETE FROM lead_owners WHERE lead_id = $1", [leadId]);
  }

  await db.query(
    "UPDATE leads SET owner = $1, owner_user_id = $2, updated_at = now() WHERE id = $3",
    [keep.length ? namesOf(people) : (freeText || null), keep.length ? people[0].id : null, leadId]);

  const had = new Set(before.map((p) => p.id));
  const has = new Set(keep);
  return {
    people,
    owner: keep.length ? namesOf(people) : (freeText || null),
    primary: keep.length ? people[0].id : null,
    added: people.filter((p) => !had.has(p.id)),
    removed: before.filter((p) => !has.has(p.id)),
    // Ids that were asked for but are not an active account.
    unknown: ids.filter((id) => !has.has(id)),
  };
}

// What to write in the lead's history after a change, or null when nothing
// actually moved.
function noteFor(change) {
  const bits = [];
  if (change.added.length) bits.push("Assigned to " + namesOf(change.added) + ".");
  if (change.removed.length) bits.push("Taken off " + namesOf(change.removed) + ".");
  return bits.length ? bits.join(" ") : null;
}

// The leads one sales person may see: theirs by name, plus anything in their
// states that nobody has been given yet.
//
// `params` is the array being built for the query; the user's id is pushed on
// to it, so this can be dropped into any WHERE clause.
function scopeClause(userId, params, alias = "l") {
  params.push(userId);
  const p = `$${params.length}`;
  return `(EXISTS (SELECT 1 FROM lead_owners lo
                    WHERE lo.lead_id = ${alias}.id AND lo.user_id = ${p})
           OR (NOT EXISTS (SELECT 1 FROM lead_owners lo2 WHERE lo2.lead_id = ${alias}.id)
               AND ${alias}.state_id IN (SELECT state_id FROM user_states WHERE user_id = ${p})))`;
}

// A lead row with its assignees, ready to send. Both shapes go out: `assignees`
// for anything new, and the two old fields for anything not updated yet.
const withPeople = (row, people) => Object.assign({}, row, {
  assignees: people || [],
  assignee_ids: (people || []).map((p) => p.id),
});

// Only the active accounts, for the picker on the lead form.
const pickable = () => U.assignable();

// Puts the two older columns back in step with `lead_owners` for the leads
// given, or for every lead when given nothing.
//
// Needed after something changes `lead_owners` without going through setFor:
// removing a user cascades their assignments away, and a lead they shared with
// somebody else would otherwise still name them.
async function resync(leadIds) {
  const all = !Array.isArray(leadIds);
  const params = all ? [] : [leadIds];
  const { rowCount } = await db.query(
    `UPDATE leads l SET
       owner = CASE WHEN h.names IS NULL AND l.owner_user_id IS NULL
                    THEN l.owner ELSE h.names END,
       owner_user_id = h.first_id
     FROM (SELECT l2.id,
                  (SELECT string_agg(u.name, ', ' ORDER BY u.name, u.id)
                     FROM lead_owners lo JOIN users u ON u.id = lo.user_id
                    WHERE lo.lead_id = l2.id) AS names,
                  (SELECT u.id FROM lead_owners lo JOIN users u ON u.id = lo.user_id
                    WHERE lo.lead_id = l2.id ORDER BY u.name, u.id LIMIT 1) AS first_id
             FROM leads l2 ${all ? "" : "WHERE l2.id = ANY($1::int[])"}) h
     WHERE h.id = l.id
       AND (l.owner_user_id IS DISTINCT FROM h.first_id
            OR (h.names IS NOT NULL AND l.owner IS DISTINCT FROM h.names))`,
    params);
  return rowCount;
}

module.exports = {
  idsIn, mentioned, resolve, namesOf,
  forLead, forLeads, setFor, noteFor, scopeClause, withPeople, pickable, resync,
};
