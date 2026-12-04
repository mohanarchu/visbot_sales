// The follow-ups bell in the panel's header.
//
// A follow-up date is a promise to ring somebody back, and a panel that only
// shows it on the lead's own page relies on somebody going looking. This counts
// what is due and puts the list one click away, wherever you are in the panel.
//
// "Due" means late or today — what the badge counts. The next few days are
// listed underneath, greyed, so a quiet morning can be used to get ahead.
import { h, clear, icon, chip } from "./ui.js";
import { dueLabel, fmtDate, daysUntil } from "./fmt.js";

// How often to ask again. Follow-ups are set a day at a time, so this is about
// catching the date rolling over and anything the office added elsewhere, not
// about being live to the second.
export const POLL_MS = 150000;

// Leads already announced on this browser, so a reload does not re-announce
// them. Kept small: ids drop out as leads are dealt with.
const SEEN_KEY = "visbot.due.seen";
const WANT_KEY = "visbot.due.notify";

const store = {
  read(key, fallback) {
    try {
      const raw = localStorage.getItem(key);
      return raw === null ? fallback : JSON.parse(raw);
    } catch { return fallback; }
  },
  write(key, value) {
    try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* private mode */ }
  },
};

// What the badge says. Over ninety-nine it stops being a number worth reading.
export const badgeText = (n) => (n > 99 ? "99+" : String(n || ""));

// One lead, as a line in the list.
function dueRow(l, { onPick } = {}) {
  const late = daysUntil(l.next_followup) < 0;
  const a = h("a.due-item" + (late ? ".is-late" : ""), { href: "/leads/" + l.id },
    h("span.due-who",
      h("span.due-name", { text: l.name }),
      h("span.due-sub", {
        text: [l.phone, l.company || l.city].filter(Boolean).join(" · ") || "No contact details",
      })),
    h("span.due-when", chip(dueLabel(l.next_followup), late ? "warn" : "muted")));
  if (onPick) a.addEventListener("click", onPick);
  return a;
}

// The whole list, built from one answer of /followups. Pure: the tests render
// it with a hand-written response.
export function dueList(res, { onPick } = {}) {
  const d = (res && res.data) || {};
  const counts = (res && res.counts) || {};
  const late = d.late || [];
  const today = d.today || [];
  const soon = d.soon || [];

  if (!late.length && !today.length && !soon.length) {
    return h("div.due-empty",
      icon("check"),
      h("p", { text: "No follow-ups due." }),
      h("p.muted", { text: "Set a date on a lead and it shows up here." }));
  }

  const group = (title, rows, tone) => (rows.length
    ? h("div.due-group",
        h("div.due-head" + (tone ? "." + tone : ""), { text: title }),
        rows.map((l) => dueRow(l, { onPick })))
    : null);

  return h("div.due-rows",
    group(late.length === 1 ? "1 overdue" : `${late.length} overdue`, late, "is-late"),
    group("Today", today),
    group(`Next ${res && res.soon_days ? res.soon_days : 3} days`, soon, "is-soon"),
    h("a.due-foot", { href: "/leads?due=1" }, "Open all the leads due", icon("arrow")));
}

// Announces leads that have become due, once each, if the office has asked for
// it. Browsers only grant permission from a click, so this never asks by
// itself: the button in the panel does that.
function announce(res) {
  if (!store.read(WANT_KEY, false)) return;
  if (typeof Notification === "undefined" || Notification.permission !== "granted") return;

  const d = (res && res.data) || {};
  const due = [...(d.late || []), ...(d.today || [])];
  const seen = new Set(store.read(SEEN_KEY, []));
  const fresh = due.filter((l) => !seen.has(l.id));
  if (!fresh.length) {
    // Keep the list in step so a lead that comes back round is announced again.
    store.write(SEEN_KEY, due.map((l) => l.id));
    return;
  }

  const first = fresh[0];
  const body = fresh.length === 1
    ? `${first.name}${first.phone ? " · " + first.phone : ""} — ${dueLabel(first.next_followup)}`
    : `${first.name} and ${fresh.length - 1} more are waiting for a call.`;
  try {
    new Notification(fresh.length === 1 ? "Follow-up due" : `${fresh.length} follow-ups due`, {
      body,
      tag: "visbot-followups",
      icon: "/assets/logo-mark.png",
    });
  } catch { /* some browsers refuse a constructed notification; the bell still shows it */ }

  store.write(SEEN_KEY, due.map((l) => l.id));
}

// The bell itself.
//
// `load` is injected so this can be tested without a server; the panel passes
// the real API call.
export function followupBell({ load, navigate, pollMs = POLL_MS } = {}) {
  const badge = h("span.bell-n", { hidden: true });
  const btn = h("button.bell", {
    type: "button", "aria-label": "Follow-ups due", "aria-expanded": "false",
    title: "Follow-ups due",
  }, icon("clock"), badge);

  const body = h("div.due-body");
  const notifyBtn = h("button.btn.btn--ghost.btn--sm", { type: "button" });
  const pop = h("div.due-pop", { hidden: true },
    h("div.due-top", h("strong", { text: "Follow-ups" }), h("span.spacer"), notifyBtn),
    body);
  const wrap = h("div.bellwrap", btn, pop);

  let open = false;
  let latest = null;

  const paintNotify = () => {
    const can = typeof Notification !== "undefined";
    notifyBtn.hidden = !can;
    if (!can) return;
    const want = store.read(WANT_KEY, false) && Notification.permission === "granted";
    notifyBtn.textContent = want ? "Alerts on" : "Alert me";
    notifyBtn.classList.toggle("is-on", !!want);
    notifyBtn.title = Notification.permission === "denied"
      ? "This browser is blocking notifications for the panel"
      : "Show a desktop notification when a follow-up falls due";
  };

  notifyBtn.addEventListener("click", async () => {
    if (typeof Notification === "undefined") return;
    if (store.read(WANT_KEY, false) && Notification.permission === "granted") {
      store.write(WANT_KEY, false);
      return paintNotify();
    }
    let allowed = Notification.permission === "granted";
    if (!allowed && Notification.permission !== "denied") {
      try { allowed = (await Notification.requestPermission()) === "granted"; } catch { allowed = false; }
    }
    store.write(WANT_KEY, allowed);
    // Everything already due was not announced, so it is not announced now
    // either: the point is to hear about what falls due next.
    if (allowed && latest) {
      const d = latest.data || {};
      store.write(SEEN_KEY, [...(d.late || []), ...(d.today || [])].map((l) => l.id));
    }
    paintNotify();
  });

  const paint = (res) => {
    latest = res;
    const n = (res && res.counts && res.counts.due) || 0;
    badge.textContent = badgeText(n);
    badge.hidden = !n;
    btn.classList.toggle("has-due", !!n);
    btn.setAttribute("aria-label",
      n ? `${n} follow-up${n === 1 ? "" : "s"} due` : "Follow-ups due");
    if (open) {
      clear(body).append(dueList(res, { onPick: () => setOpen(false) }));
    }
  };

  let lastAt = 0;
  const refresh = async () => {
    try {
      paint(await load());
      lastAt = Date.now();
    } catch {
      // A failed poll says nothing: the last count stays rather than the bell
      // claiming there is nothing to do.
    }
    if (latest) announce(latest);
  };

  // For callers that ask often — the panel re-counts on every navigation, and a
  // route paints its title more than once. A fresh count is not worth a request
  // each time, so this one is dropped if the last was seconds ago.
  const NUDGE_MS = 20000;
  const nudge = () => {
    if (Date.now() - lastAt < NUDGE_MS) return Promise.resolve();
    return refresh();
  };

  function setOpen(next) {
    open = next;
    pop.hidden = !next;
    btn.setAttribute("aria-expanded", next ? "true" : "false");
    wrap.classList.toggle("is-open", next);
    if (next) {
      paintNotify();
      clear(body).append(latest
        ? dueList(latest, { onPick: () => setOpen(false) })
        : h("p.muted", { style: { margin: 0, fontSize: ".86rem" }, text: "Loading…" }));
      refresh();
    }
  }

  btn.addEventListener("click", (e) => {
    e.stopPropagation();
    setOpen(!open);
  });
  pop.addEventListener("click", (e) => e.stopPropagation());

  // Clicking anywhere else, or Escape, closes it.
  if (typeof document !== "undefined" && document.addEventListener) {
    document.addEventListener("click", () => { if (open) setOpen(false); });
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && open) setOpen(false);
    });
  }

  // A link inside the list is an ordinary href; the panel's router handles it,
  // so nothing here needs to navigate. `navigate` is kept for the caller that
  // wants the bell to close and move in one step.
  if (navigate) wrap.addEventListener("visbot:navigate", () => setOpen(false));

  return { el: wrap, refresh, nudge, paint, isOpen: () => open, pollMs };
}

// Starts the polling. Separate from building the bell so a test can render it
// without a timer running.
export function startPolling(bell, { pollMs = bell.pollMs || POLL_MS } = {}) {
  bell.refresh();
  const timer = setInterval(() => {
    // A background tab need not keep asking; it catches up when it comes back.
    if (typeof document !== "undefined" && document.hidden) return;
    bell.refresh();
  }, pollMs);
  if (typeof document !== "undefined" && document.addEventListener) {
    document.addEventListener("visibilitychange", () => {
      if (!document.hidden) bell.refresh();
    });
  }
  return () => clearInterval(timer);
}
