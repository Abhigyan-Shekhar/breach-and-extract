/* Breach & Extract — shared client helpers (team platform + admin). */
const BE = (() => {
  const URL = "https://uucuzwxnekiemkokfsuh.supabase.co";
  const KEY = "sb_publishable_gwqnPshG_fx2o-qiKTgGbg_FIhjW0k4"; // publishable key: safe in the browser

  const ERRORS = {
    BAD_EVENT_CODE: "That event code is wrong. Ask a coordinator for today's code.",
    BAD_NAME: "Team name must be 2–32 characters.",
    BAD_MEMBERS: "Enter both agents' names (2–40 characters each).",
    TEAM_EXISTS: "That team name is taken. If it's yours, use “Join partner” with your team code.",
    EVENT_FULL: "The event is full.",
    BAD_REJOIN: "No team matches that name and team code.",
    BAD_TOKEN: "Your session has expired. Please sign in again.",
    ROUND_CLOSED: "This round is closed.",
    ROUND_LOCKED: "This round hasn't started yet.",
    DISQUALIFIED: "Your team has been disqualified. See a coordinator.",
    NOT_QUALIFIED: "Your team didn't qualify for this round.",
    NOT_FINALIST: "Only the five finalist teams can enter the Final Interrogation.",
    STAGE_LOCKED: "That stage is still locked.",
    NO_ATTEMPTS_LEFT: "No attempts left on this question.",
    NO_MORE_HINTS: "You've used all three hints for this stage.",
    BAD_EXIT_CODE: "Exit code rejected.",
    ALREADY_SUBMITTED: "Your team has already submitted. Answers are locked.",
    BAD_LOGIN: "Wrong email or password.",
    LEADER_ONLY: "Only Agent 01 (the team leader) can play Round 1.",
    TIME_UP: "Time's up. Your Round 1 answers are sealed.",
    NOT_STARTED: "Press begin first.",
    BAD_QUESTION: "That question doesn't exist.",
    EMPTY_ANSWER: "Enter an answer first.",
    UNANSWERED: "Answer every question in all six stages before submitting.",
    NO_AGENT: "That agent doesn't exist.",
    BAD_ADMIN: "Wrong admin password.",
    WEAK_PASSWORD: "Use at least 8 characters.",
  };

  async function rpc(fn, args = {}) {
    let res;
    try {
      res = await fetch(`${URL}/rest/v1/rpc/${fn}`, {
        method: "POST",
        headers: { apikey: KEY, "Content-Type": "application/json" },
        body: JSON.stringify(args),
      });
    } catch (e) {
      throw Object.assign(new Error("Connection lost. Retrying…"), { code: "NETWORK" });
    }
    const text = await res.text();
    const data = text ? JSON.parse(text) : null;
    if (!res.ok) {
      const code = (data && data.message) || "ERROR";
      throw Object.assign(new Error(ERRORS[code] || code), { code });
    }
    return data;
  }

  /* server clock offset so every device agrees on timers */
  let skew = 0;
  const syncClock = iso => { if (iso) skew = new Date(iso).getTime() - Date.now(); };
  const now = () => Date.now() + skew;

  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const fmt = ms => {
    const neg = ms < 0; ms = Math.abs(ms);
    const s = Math.floor(ms / 1000), m = Math.floor(s / 60), h = Math.floor(m / 60);
    const out = (h ? h + ":" + String(m % 60).padStart(2, "0") : String(m).padStart(2, "0")) + ":" + String(s % 60).padStart(2, "0");
    return (neg ? "-" : "") + out;
  };
  const clockTime = iso => iso ? new Date(iso).toLocaleTimeString("en-IN", { hour: "2-digit", minute: "2-digit", second: "2-digit" }) : "—";

  function toast(msg, kind = "") {
    let box = $("#toasts");
    if (!box) { box = document.createElement("div"); box.id = "toasts"; document.body.appendChild(box); }
    const t = document.createElement("div");
    t.className = "toast " + kind; t.innerHTML = msg;
    box.appendChild(t);
    setTimeout(() => t.classList.add("out"), 3600);
    setTimeout(() => t.remove(), 4200);
  }

  function confirmBox(title, body, okLabel = "Confirm", danger = false) {
    return new Promise(resolve => {
      const m = document.createElement("div");
      m.className = "modal";
      m.innerHTML = `<div class="modal-card"><div class="kicker">${danger ? "Warning" : "Confirm"}</div><h3>${title}</h3><p>${body}</p>
        <div class="row end"><button class="btn ghost" data-v="0">Cancel</button><button class="btn ${danger ? "" : "dark"}" data-v="1">${okLabel}</button></div></div>`;
      document.body.appendChild(m);
      requestAnimationFrame(() => m.classList.add("show"));
      m.addEventListener("click", e => {
        const v = e.target.dataset.v;
        if (v === undefined && e.target !== m) return;
        m.classList.remove("show"); setTimeout(() => m.remove(), 250);
        resolve(v === "1");
      });
    });
  }

  /* text scramble used for headings */
  function scramble(el, text) {
    const glyphs = "!<>-_\\/[]{}=+*^?#01ABCDEFX";
    const final = text ?? el.textContent; let f = 0; const total = 18;
    const run = () => {
      el.textContent = [...final].map((ch, i) => ch === " " ? " " : (i < (f / total) * final.length ? ch : glyphs[Math.random() * glyphs.length | 0])).join("");
      if (++f <= total) setTimeout(run, 30); else el.textContent = final;
    };
    run();
  }

  return { rpc, syncClock, now, esc, $, $$, fmt, clockTime, toast, confirmBox, scramble };
})();
