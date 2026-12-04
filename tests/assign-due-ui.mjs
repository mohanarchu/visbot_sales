// Two things the panel gained: a lead can be handed to several people, and the
// header counts what is waiting for a call.
//
//   node tests/assign-due-ui.mjs
//
// Runs the real render functions against a DOM stand-in. What this guards
// against: a picker that sends one id when several are ticked, a badge that
// shows a count when nothing is due, and class names no stylesheet defines —
// which do not throw, they just render as an unstyled heap.
import { readFileSync } from "node:fs";
import { install } from "./dom-shim.mjs";
install();

// localStorage: the bell remembers whether alerts were asked for. Not part of
// the shim, because only this view uses it.
const mem = new Map();
globalThis.localStorage = {
  getItem: (k) => (mem.has(k) ? mem.get(k) : null),
  setItem: (k, v) => mem.set(k, String(v)),
  removeItem: (k) => mem.delete(k),
  clear: () => mem.clear(),
};

const io_read = (p) => readFileSync(new URL("../" + p, import.meta.url), "utf8");

let pass = 0;
const fails = [];
const ok = (m) => { pass++; console.log("  PASS  " + m); };
const bad = (m, d) => { fails.push(m); console.log("  FAIL  " + m + "\n     " + (d || "")); };
const say = (m) => console.log("\n== " + m);
const is = (got, want, m) => (String(got) === String(want)
  ? ok(m) : bad(m, `got ${JSON.stringify(got)}, wanted ${JSON.stringify(want)}`));

const vocab = await import("../admin-app/js/vocab.js");
vocab.SOURCES.push({ key: "phone", label: "Phone call" }, { key: "referral", label: "Referral" });
vocab.STATUSES.push({ key: "new", label: "New", chip: "info" }, { key: "won", label: "Won", chip: "ok" });
vocab.PRIORITIES.push({ key: "medium", label: "Medium" }, { key: "high", label: "High" });

const { assigneePicker } = await import("../admin-app/js/widgets.js");
const F = await import("../admin-app/js/followups.js");
const { leadForm, leadDetail, leadsList } = await import("../admin-app/js/views/leads.js");

// --------------------------------------------------------------- helpers ---
const walk = (n, fn) => { fn(n); (n.children || []).forEach((c) => walk(c, fn)); };
const allNamed = (root, name) => {
  const out = [];
  walk(root, (n) => { if (n.attrs && n.attrs.name === name) out.push(n); });
  return out;
};
const withClass = (root, cls) => {
  const out = [];
  walk(root, (n) => { if (n.classList && n.classList.contains(cls)) out.push(n); });
  return out;
};
const textOf = (root) => root.textContent;

const CSS = io_read("css/admin.css") + io_read("admin-app/css/app.css");
const classesIn = (n, out = new Set()) => {
  (n.classList ? [...n.classList.set] : []).forEach((c) => out.add(c));
  (n.children || []).forEach((c) => classesIn(c, out));
  return out;
};
const undefinedClasses = (node) => [...classesIn(node)].filter((c) =>
  !new RegExp("\\." + c.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + "(?![a-zA-Z0-9_-])").test(CSS));

const TEAM = [
  { id: 4, name: "Guna North", role: "sales", role_label: "Sales" },
  { id: 7, name: "Ravi South", role: "sales", role_label: "Sales" },
  { id: 9, name: "Office Manager", role: "manager", role_label: "Manager" },
];

// ======================================================= the picker itself ==
say("the picker takes any number of people");
{
  const p = assigneePicker(TEAM, []);
  is(p.ids().length, 0, "nobody is ticked to start with");
  is(textOf(p.el).includes("Nobody yet"), true, "and it says so");
  is(undefinedClasses(p.el).join(" "), "", "every class it emits is defined in the stylesheets");

  const boxes = allNamed(p.el, "owner_user_ids");
  is(boxes.length, 3, "one box per person");
  boxes[0].checked = true;
  boxes[0].dispatch("change");
  is(p.ids().join(","), "4", "ticking one gives that id");
  is(textOf(p.el).includes("Guna North"), true, "and names them");

  boxes[1].checked = true;
  boxes[1].dispatch("change");
  is(p.ids().join(","), "4,7", "ticking a second gives both ids");
  is(textOf(p.el).includes("2 people"), true, "the count line says how many");
}

say("it starts with whoever already has the lead");
{
  const p = assigneePicker(TEAM, [7, 9]);
  is(p.ids().join(","), "7,9", "both are ticked");
  const boxes = allNamed(p.el, "owner_user_ids");
  is(boxes.map((b) => (b.checked ? "x" : "-")).join(""), "-xx", "and in the right boxes");

  // Clear takes everybody off, which is how a lead goes back to the pool.
  const clear = withClass(p.el, "btn--sm")[0];
  clear.dispatch("click");
  is(p.ids().length, 0, "Clear takes everybody off");
}

say("ids that are not numbers are ignored rather than sent on");
{
  const p = assigneePicker(TEAM, ["7", null, undefined, "nonsense"]);
  is(p.ids().join(","), "7", "only the real id is ticked");
}

say("an empty team says so instead of showing an empty grid");
{
  const p = assigneePicker([], []);
  is(p.any, false, "the picker knows it has nobody");
  is(textOf(p.el).includes("nobody to assign"), true, "and explains why it is empty");
  is(undefinedClasses(p.el).join(" "), "", "its classes are defined too");
}

// ===================================================== the lead form uses it =
const LEAD = {
  id: 12, name: "Shared Lead", phone: "9000000001", source: "phone", status: "new",
  priority: "medium", owner: "Guna North, Ravi South", owner_user_id: 4,
  assignees: [TEAM[0], TEAM[1]], assignee_ids: [4, 7],
  created_at: "2026-12-01T05:00:00Z", updated_at: "2026-12-01T05:00:00Z",
};

const formFor = (lead) => leadForm.render(
  { lead: lead ? { data: { lead } } : null, team: TEAM, states: [], referrers: [] },
  { params: lead ? { id: String(lead.id) } : {}, query: {}, navigate() {} });

say("the lead form asks who is handling it");
{
  const form = formFor(LEAD);
  const boxes = allNamed(form, "owner_user_ids");
  is(boxes.length, 3, "the team is offered as checkboxes");
  is(boxes.filter((b) => b.checked).length, 2, "the two who hold it are ticked");
  is(allNamed(form, "owner_user_id").length, 0,
     "and the old single-choice dropdown is gone");
  is(undefinedClasses(form).join(" "), "", "every class the form emits is defined");
}

say("a new lead starts with nobody on it");
{
  const form = formFor(null);
  is(allNamed(form, "owner_user_ids").filter((b) => b.checked).length, 0, "no boxes ticked");
  const hiddenOwner = allNamed(form, "owner")[0];
  is(hiddenOwner.getAttribute("value"), "", "and no typed-in owner to carry over");
}

say("a name typed in before the user list existed is carried, not erased");
{
  const form = formFor({ ...LEAD, assignees: [], assignee_ids: [], owner: "Ravi (phone)", owner_user_id: null });
  is(allNamed(form, "owner")[0].getAttribute("value"), "Ravi (phone)",
     "the hidden field still holds the typed name");
  is(allNamed(form, "owner_user_ids").filter((b) => b.checked).length, 0, "and nobody is ticked");
}

// ======================================================= the lead's own page =
say("the lead page shows everyone on it and can change the list");
{
  const el = leadDetail.render(
    { data: { lead: LEAD, notes: [] }, team: TEAM },
    { params: { id: "12" }, query: {}, navigate() {}, reload() {} });
  const who = withClass(el, "who");
  is(who.length > 0, true, "the names are shown as chips");
  is(textOf(who[0]).includes("Guna North") && textOf(who[0]).includes("Ravi South"), true,
     "both of them");
  is(allNamed(el, "owner_user_ids").length, 3, "and the whole team can be ticked");
  is(undefinedClasses(el).join(" "), "", "every class the page emits is defined");
}

say("a lead nobody holds says so");
{
  const el = leadDetail.render(
    { data: { lead: { ...LEAD, assignees: [], assignee_ids: [], owner: null }, notes: [] }, team: TEAM },
    { params: { id: "12" }, query: {}, navigate() {}, reload() {} });
  is(textOf(el).includes("Nobody is handling this lead yet"), true, "the panel explains the next step");
}

// ============================================================== the list =====
say("the leads list names everyone on a lead, and can filter by them");
{
  const el = leadsList.render({
    data: [LEAD, { ...LEAD, id: 13, name: "Lonely Lead", assignees: [], assignee_ids: [], owner: null }],
    meta: { total: 2, page: 1, pages: 1, per_page: 25 },
    tab_counts: { new: 2 }, all_count: 2, states: [], team: TEAM,
  }, { query: {}, navigate() {} });

  const who = withClass(el, "who");
  is(who.length, 1, "only the shared lead gets name chips");
  is(textOf(who[0]).includes("Ravi South"), true, "and both names are in them");
  is(textOf(el).includes("Nobody"), true, "the unassigned one reads as nobody's");

  const ownerSel = allNamed(el, "owner")[0];
  is(!!ownerSel, true, "there is a filter by who holds the lead");
  is(textOf(ownerSel).includes("Guna North's leads"), true, "each person is an option");
  is(textOf(ownerSel).includes("nobody yet"), true, "and so is nobody");
  is(undefinedClasses(el).join(" "), "", "every class the list emits is defined");
}

// ========================================================== the due bell =====
const DUE = {
  data: {
    late: [{ id: 1, name: "Late Lead", phone: "9000000001", company: "Late Works",
             next_followup: "2020-01-01", status: "new", priority: "high", bucket: "late" }],
    today: [{ id: 2, name: "Today Lead", phone: "9000000002", city: "Coimbatore",
              next_followup: new Date().toISOString().slice(0, 10), status: "quoted",
              priority: "medium", bucket: "today" }],
    soon: [{ id: 3, name: "Soon Lead", phone: "9000000003",
             next_followup: "2099-01-01", status: "new", priority: "low", bucket: "soon" }],
  },
  counts: { due: 2, late: 1, today: 1, soon: 1 },
  soon_days: 3,
};
const EMPTY = { data: { late: [], today: [], soon: [] }, counts: { due: 0, late: 0, today: 0, soon: 0 }, soon_days: 3 };

say("the badge counts what is due, not what is coming");
{
  is(F.badgeText(0), "", "nothing due shows no number");
  is(F.badgeText(7), "7", "seven shows as seven");
  is(F.badgeText(140), "99+", "a silly number is capped");
}

say("the list groups late, today and the next few days");
{
  const el = F.dueList(DUE);
  const heads = withClass(el, "due-head").map((n) => n.textContent);
  is(heads.join(" | "), "1 overdue | Today | Next 3 days", "three headings, in that order");
  is(withClass(el, "due-item").length, 3, "one row per lead");
  is(withClass(el, "is-late").length, 2, "the overdue heading and its row are marked late");
  const first = withClass(el, "due-item")[0];
  is(first.getAttribute("href"), "/leads/1", "each row opens its lead");
  is(textOf(first).includes("Late Works"), true, "and says who it is");
  is(textOf(el).includes("Open all the leads due"), true, "with a way to see the lot");
  is(undefinedClasses(el).join(" "), "", "every class the list emits is defined");
}

say("nothing due is a sentence, not an empty box");
{
  const el = F.dueList(EMPTY);
  is(withClass(el, "due-empty").length, 1, "the empty state is shown");
  is(textOf(el).includes("No follow-ups due"), true, "and says so plainly");
  is(withClass(el, "due-item").length, 0, "with no rows");
  is(undefinedClasses(el).join(" "), "", "its classes are defined too");
}

say("the bell opens, counts and closes");
{
  let served = DUE;
  const bell = F.followupBell({ load: async () => served });
  const badge = withClass(bell.el, "bell-n")[0];
  const btn = withClass(bell.el, "bell")[0];
  const pop = withClass(bell.el, "due-pop")[0];

  is(badge.hidden, true, "the badge is hidden before the first count");
  is(pop.hidden, true, "and the list is closed");

  bell.paint(DUE);
  is(badge.textContent, "2", "two due shows as two");
  is(badge.hidden, false, "the badge appears");
  is(btn.classList.contains("has-due"), true, "and the bell marks itself");

  btn.dispatch("click", { stopPropagation() {} });
  is(bell.isOpen(), true, "clicking it opens the list");
  is(pop.hidden, false, "which is now showing");
  is(textOf(pop).includes("Late Lead"), true, "with what is due in it");

  btn.dispatch("click", { stopPropagation() {} });
  is(bell.isOpen(), false, "clicking again closes it");

  bell.paint(EMPTY);
  is(badge.hidden, true, "a cleared list hides the badge");
  is(btn.classList.contains("has-due"), false, "and unmarks the bell");
  is(undefinedClasses(bell.el).join(" "), "", "every class the bell emits is defined");
}

say("a failed count leaves the last one alone rather than claiming nothing is due");
{
  let fail = false;
  const bell = F.followupBell({
    load: async () => { if (fail) throw new Error("offline"); return DUE; },
  });
  await bell.refresh();
  const badge = withClass(bell.el, "bell-n")[0];
  is(badge.textContent, "2", "the first count arrives");
  fail = true;
  await bell.refresh();
  is(badge.textContent, "2", "and survives a failed one");
  is(badge.hidden, false, "the badge is still there");
}

say("the panel can ask often without making a request each time")
{
  let calls = 0;
  const bell = F.followupBell({ load: async () => { calls++; return DUE; } });
  await bell.nudge();
  is(calls, 1, "the first ask goes through");
  await bell.nudge();
  await bell.nudge();
  is(calls, 1, "the next two are dropped");
  await bell.refresh();
  is(calls, 2, "but asking outright always counts");
}

// ---------------------------------------------------------------------------
console.log();
if (!fails.length) {
  console.log(`all ${pass} checks passed`);
} else {
  console.log(`${pass} passed, ${fails.length} FAILED:`);
  fails.forEach((f) => console.log("  - " + f));
  process.exitCode = 1;
}
