// Agent Hub — phone remote. Talks to the Mac over the HTTP + SSE API (docs/agent-hub-remote-api.md).
"use strict";

const $ = (id) => document.getElementById(id);
const PROVIDERS = ["codex", "claude", "antigravity", "copilot", "custom"];
const NAMES = { codex: "Codex", claude: "Claude Code", antigravity: "Antigravity", copilot: "Copilot", custom: "Custom" };
const ACCENT = { codex: "#5EEAD4", claude: "#F0936A", antigravity: "#7AA7FF", copilot: "#C4A1FF", custom: "#F5C451" };
const KEYS = { esc: "\x1b", tab: "\t", up: "\x1b[A", down: "\x1b[B", right: "\x1b[C", left: "\x1b[D",
               ctrlc: "\x03", enter: "\r", y: "y", n: "n" };

let token = localStorage.getItem("agenthub.token");
let state = { agents: [], usage: [], host: "" };
let events = null;
let current = null;          // { id, es, term }
let chatProvider = null;
let zoom = Number(localStorage.getItem("agenthub.zoom") || 0);   // Mac-size mode: 0 = fit width, else font px
let phoneFont = Number(localStorage.getItem("agenthub.phoneFont") || 12);   // phone-size mode font
let worked = {};             // agent id → was working since you last looked (for "needs you" alerts)
let lostTimer = null;

// ---------- helpers

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}

async function api(path, opts = {}) {
  const headers = { "Content-Type": "application/json" };
  if (token) headers.Authorization = "Bearer " + token;
  const res = await fetch(path, { method: opts.body ? "POST" : (opts.method || "GET"), headers,
                                  body: opts.body ? JSON.stringify(opts.body) : undefined, cache: "no-store" });
  let data = {};
  try { data = await res.json(); } catch (_) {}
  if (res.status === 401 && token) { unpaired(); }
  return { ok: res.ok, status: res.status, data };
}

function toast(msg, ms = 2200) {
  const t = $("toast"); t.textContent = msg; t.hidden = false;
  clearTimeout(toast.timer); toast.timer = setTimeout(() => (t.hidden = true), ms);
}

function sheet(msg, actions) {
  $("sheet-msg").textContent = msg;
  const box = $("sheet-actions"); box.replaceChildren();
  for (const [label, cls, fn] of actions.concat([["cancel", "ghost", null]])) {
    const b = el("button", cls, label);
    b.onclick = () => { $("sheet").hidden = true; fn && fn(); };
    box.append(b);
  }
  $("sheet").hidden = false;
}
$("sheet").onclick = (e) => { if (e.target.id === "sheet") $("sheet").hidden = true; };

function ago(iso) {
  if (!iso) return "";
  const s = (Date.now() - new Date(iso).getTime()) / 1000;
  if (s < 60) return "now";
  if (s < 3600) return Math.floor(s / 60) + "m";
  if (s < 86400) return Math.floor(s / 3600) + "h";
  return Math.floor(s / 86400) + "d";
}

function fmtTokens(n) {
  if (n >= 1e9) return (n / 1e9).toFixed(1) + "B";
  if (n >= 1e6) return (n / 1e6).toFixed(1) + "M";
  if (n >= 1e3) return (n / 1e3).toFixed(1) + "k";
  return String(n);
}

function meterColor(p) { return p >= 85 ? "#F87171" : p >= 60 ? "#F5C451" : "#4ADE80"; }

function show(screen) {
  for (const s of ["pair", "main", "term", "new"]) $(s).hidden = s !== screen;
}

// ---------- pairing

function guessDeviceName() {
  const ua = navigator.userAgent;
  if (/iPhone/.test(ua)) return "iPhone";
  if (/iPad/.test(ua)) return "iPad";
  if (/Android/.test(ua)) return "Android phone";
  return "Browser";
}

function unpaired(msg) {
  token = null;
  localStorage.removeItem("agenthub.token");
  closeEvents(); closeTerm();
  $("pair-name").value = localStorage.getItem("agenthub.name") || guessDeviceName();
  $("pair-msg").textContent = msg || "";
  show("pair");
}

async function pair(code) {
  code = code.replace(/[^a-z0-9]/gi, "").toUpperCase();
  if (code.length !== 8) { $("pair-msg").textContent = "the code has 8 characters"; return; }
  const name = $("pair-name").value.trim() || guessDeviceName();
  $("pair-go").disabled = true; $("pair-msg").textContent = "";
  const r = await api("/api/pair", { body: { code, name } }).catch(() => ({ ok: false, data: { error: "can't reach the Mac" } }));
  $("pair-go").disabled = false;
  if (!r.ok) { $("pair-msg").textContent = r.data.error || "pairing failed"; return; }
  token = r.data.token;
  localStorage.setItem("agenthub.token", token);
  localStorage.setItem("agenthub.name", name);
  start();
}

$("pair-go").onclick = () => pair($("pair-code").value);
$("pair-code").addEventListener("keydown", (e) => { if (e.key === "Enter") pair($("pair-code").value); });
$("pair-code").addEventListener("input", (e) => {
  const v = e.target.value.replace(/[^a-z0-9]/gi, "").toUpperCase().slice(0, 8);
  e.target.value = v.length > 4 ? v.slice(0, 4) + "-" + v.slice(4) : v;
});

// ---------- live state

function openEvents() {
  closeEvents();
  events = new EventSource("/api/events?t=" + encodeURIComponent(token));
  events.addEventListener("state", (e) => {
    state = JSON.parse(e.data);
    $("conn").className = "conn live";
    setLost(false);
    checkAlerts();
    render();
  });
  events.onerror = async () => {
    $("conn").className = "conn bad";
    setLost(true);
    // EventSource can't see the status code: check whether we were unpaired.
    const r = await api("/api/ping").catch(() => null);
    if (r && r.ok && !r.data.paired) unpaired("This phone was removed on the Mac. Pair it again.");
  };
}

function closeEvents() { if (events) { events.close(); events = null; } }

// ---------- connection banner, alerts, pull to refresh

/// Show the banner only if the Mac stays unreachable for a few seconds (brief blips are normal on 4G).
function setLost(lost) {
  if (!lost) { clearTimeout(lostTimer); lostTimer = null; $("banner").hidden = true; return; }
  if (!lostTimer) lostTimer = setTimeout(() => ($("banner").hidden = false), 3000);   // retries don't restart the wait
}
$("banner-retry").onclick = () => { $("banner").hidden = true; start(); };

let audio = null;
document.addEventListener("touchend", () => {             // iOS only plays sound after a tap
  const AC = window.AudioContext || window.webkitAudioContext;
  if (!audio && AC) audio = new AC();
  if (audio && audio.state === "suspended") audio.resume();
}, { passive: true });

function beep() {
  if (!audio) return;
  for (const [f, t] of [[880, 0], [1320, 0.16]]) {
    const o = audio.createOscillator(), g = audio.createGain();
    o.frequency.value = f; o.connect(g); g.connect(audio.destination);
    g.gain.setValueAtTime(0.0001, audio.currentTime + t);
    g.gain.exponentialRampToValueAtTime(0.25, audio.currentTime + t + 0.02);
    g.gain.exponentialRampToValueAtTime(0.0001, audio.currentTime + t + 0.15);
    o.start(audio.currentTime + t); o.stop(audio.currentTime + t + 0.16);
  }
}

/// An agent that was working and now waits for you (or asks a question) gets a banner and a sound.
function checkAlerts() {
  const ready = [];
  for (const a of state.agents) {
    if (a.state !== "running") { delete worked[a.id]; continue; }
    if (a.busy) { worked[a.id] = true; continue; }
    if (worked[a.id] && (a.waiting || (a.options && a.options.length))) {
      delete worked[a.id];
      if (!(current && current.id === a.id && document.visibilityState === "visible")) ready.push(a);
    }
  }
  if (!ready.length) return;
  const box = $("alert");
  box.textContent = ready.map((a) => a.name).join(", ") + (ready.length > 1 ? " need you" : " needs you") + ": tap to open";
  box.onclick = () => { box.hidden = true; openTerm(ready[0].id); };
  box.hidden = false;
  clearTimeout(checkAlerts.t); checkAlerts.t = setTimeout(() => (box.hidden = true), 15000);
  beep();
  if (navigator.vibrate) navigator.vibrate(150);
  if (current) toast(ready[0].name + " needs you", 3000);
}

// Pull down at the top of a list to refresh.
for (const tab of document.querySelectorAll("#main .tab")) {
  let y0 = null, pulled = false;
  tab.addEventListener("touchstart", (e) => { y0 = tab.scrollTop <= 0 ? e.touches[0].clientY : null; }, { passive: true });
  tab.addEventListener("touchmove", (e) => {
    if (y0 == null) return;
    pulled = e.touches[0].clientY - y0 > 70;
    $("ptr").hidden = !pulled;
  }, { passive: true });
  tab.addEventListener("touchend", () => {
    if (pulled) { refreshAll(); toast("refreshing…", 1000); }
    y0 = null; pulled = false; $("ptr").hidden = true;
  });
}

async function refreshAll() {
  await api("/api/usage/refresh", { body: {} }).catch(() => null);
  const r = await api("/api/state").catch(() => null);
  if (r && r.ok) { state = r.data; render(); setLost(false); } else setLost(true);
  if (!$("tab-chats").hidden) setTimeout(loadChats, 1500);
  if (!events || events.readyState === 2) openEvents();
}


function render() {
  $("host").textContent = state.host || "";
  $("more-host").textContent = state.host || "your Mac";
  renderAgents();
  if (!$("tab-usage").hidden) renderUsage();
  if (current) renderTermHeader();
}

function renderAgents() {
  const box = $("agents"); box.replaceChildren();
  if (!state.agents.length) {
    box.append(el("div", "empty", "No agents yet. Add one on the Mac, or resume a chat from the chats tab."));
    return;
  }
  for (const p of PROVIDERS) {
    const list = state.agents.filter((a) => a.provider === p);
    if (!list.length) continue;
    const g = el("div", "group");
    const h = el("div", "group-h", NAMES[p]); h.style.color = ACCENT[p];
    g.append(h);
    for (const a of list) {
      const row = el("div", "row");
      const asks = a.options && a.options.length > 0;
      if (a.waiting || asks) row.classList.add("waiting");
      row.append(el("i", "state " + (a.state === "running" ? (a.busy ? "busy" : a.waiting || asks ? "waiting" : "running") : a.state)));
      const body = el("div", "body");
      body.append(el("div", "name", a.name));
      body.append(el("div", "sub", a.preview || a.title || a.folder));
      row.append(body);
      if (a.unseen && !a.waiting) row.append(el("i", "unseen"));
      row.append(el("div", "meta" + (a.waiting || asks ? " needs" : ""), a.state !== "running" ? (a.state === "exited" ? "exited" : "idle") :
                    a.busy ? "working" : asks ? "asks you" : a.waiting ? "needs you" : ago(a.startedAt)));
      row.onclick = () => openTerm(a.id);
      g.append(row);
    }
    box.append(g);
  }
}

// ---------- tabs

for (const b of document.querySelectorAll(".tabs button")) {
  b.onclick = () => {
    for (const x of document.querySelectorAll(".tabs button")) x.classList.toggle("on", x === b);
    for (const t of ["agents", "chats", "usage", "more"]) $("tab-" + t).hidden = t !== b.dataset.tab;
    if (b.dataset.tab === "chats") loadChats();
    if (b.dataset.tab === "usage") renderUsage();
  };
}

// ---------- chats

let chatTimer = null;
$("chat-q").addEventListener("input", () => { clearTimeout(chatTimer); chatTimer = setTimeout(loadChats, 250); });

function renderChatFilter() {
  const box = $("chat-filter"); box.replaceChildren();
  for (const p of [null, "codex", "claude", "antigravity", "copilot"]) {
    const b = el("button", chatProvider === p ? "on" : "", p ? NAMES[p] : "all");
    b.onclick = () => { chatProvider = p; loadChats(); };
    box.append(b);
  }
}

async function loadChats() {
  renderChatFilter();
  const q = new URLSearchParams();
  if (chatProvider) q.set("provider", chatProvider);
  if ($("chat-q").value.trim()) q.set("q", $("chat-q").value.trim());
  const r = await api("/api/chats?" + q).catch(() => null);
  const box = $("chats"); box.replaceChildren();
  if (!r || !r.ok) { box.append(el("div", "empty", "Couldn't load chats.")); return; }
  if (!r.data.chats.length) { box.append(el("div", "empty", "No chats found.")); return; }
  for (const c of r.data.chats) {
    const row = el("div", "row chat");
    const dot = el("i", "state"); dot.style.background = ACCENT[c.provider]; row.append(dot);
    const body = el("div", "body");
    body.append(el("div", "name", c.title));
    const sub = el("div", "sub", c.folder);
    if (c.openHere) sub.prepend(el("span", "here", "● open · "));
    else if (c.openElsewhere) sub.prepend(el("span", "live", "● in " + c.openElsewhere + " · "));
    body.append(sub);
    row.append(body);
    row.append(el("div", "meta", ago(c.date)));
    row.onclick = () => c.openHere ? openTerm(c.openHere) :
      sheet(c.title, [["resume this chat", "primary", () => resumeChat(c, false)]]);
    box.append(row);
  }
}

async function resumeChat(c, fork) {
  const r = await api("/api/chats/open", { body: { id: c.id, provider: c.provider, fork } });
  if (r.ok) { openTerm(r.data.agent); return; }
  if (r.status === 409 && r.data.openElsewhere) {
    sheet(r.data.error, [["open a copy", "primary", () => resumeChat(c, true)]]);
  } else toast(r.data.error || "couldn't open that chat");
}

// ---------- usage

function renderUsage() {
  const box = $("usage"); box.replaceChildren();
  if (!state.usage.length) { box.append(el("div", "empty", "Reading usage…")); return; }
  for (const u of state.usage) {
    const card = el("div", "card");
    const lab = el("div", "label", u.providerName); lab.style.color = ACCENT[u.provider]; card.append(lab);
    if (!u.available) { card.append(el("div", "muted small", u.note || "no data on this Mac")); box.append(card); continue; }
    for (const [w, name] of [[u.primary, "5h window"], [u.secondary, "week"]]) {
      if (!w) continue;
      const m = el("div", "meter"), line = el("div", "line");
      const label = w.windowMinutes >= 1440 ? "week" : w.windowMinutes ? Math.round(w.windowMinutes / 60) + "h window" : name;
      line.append(el("span", "", label), el("span", "", Math.round(w.usedPercent) + "%"));
      const bar = el("div", "bar"), fill = el("i");
      fill.style.width = Math.min(100, w.usedPercent) + "%"; fill.style.background = meterColor(w.usedPercent);
      bar.append(fill); m.append(line, bar);
      if (w.resetsAt) m.append(el("div", "muted small", "resets " + new Date(w.resetsAt).toLocaleString([], { weekday: "short", hour: "2-digit", minute: "2-digit" })));
      card.append(m);
    }
    const stats = el("div", "stats");
    for (const [k, v] of [["today", fmtTokens(u.tokensToday)], ["7 days", fmtTokens(u.tokensWeek)], ["sessions", u.sessionsWeek]]) {
      const d = el("div", "", String(v)); d.prepend(el("span", "", k)); stats.append(d);
    }
    card.append(stats);
    if (u.days && u.days.length) {
      const max = Math.max(1, ...u.days.map((d) => d.tokens));
      const week = el("div", "week");
      for (const d of u.days) { const i = el("i"); i.style.height = Math.max(4, (d.tokens / max) * 100) + "%"; i.style.background = ACCENT[u.provider]; i.style.opacity = d.tokens ? 0.8 : 0.2; week.append(i); }
      card.append(week);
    }
    if (u.note) card.append(el("div", "muted small", u.note));
    box.append(card);
  }
}
$("usage-refresh").onclick = async () => { await api("/api/usage/refresh", { body: {} }); toast("refreshing…"); };

// ---------- terminal

function agentById(id) { return state.agents.find((a) => a.id === id); }

function openTerm(id) {
  closeTerm();
  show("term");
  const term = new Terminal({
    cols: 120, rows: 36, scrollback: 5000, convertEol: false, cursorBlink: false, disableStdin: false,
    fontFamily: 'ui-monospace, "SF Mono", Menlo, monospace', fontSize: 11,
    theme: { background: "#0A0C10", foreground: "#D7DEE8", cursor: "#D7DEE8", selectionBackground: "#2A3445",
             black: "#1B1F27", red: "#F87171", green: "#4ADE80", yellow: "#F5C451", blue: "#7AA7FF", magenta: "#C4A1FF",
             cyan: "#5EEAD4", white: "#D7DEE8", brightBlack: "#4C5566", brightRed: "#FCA5A5", brightGreen: "#86EFAC",
             brightYellow: "#FDE68A", brightBlue: "#A5C4FF", brightMagenta: "#DDD6FE", brightCyan: "#99F6E4", brightWhite: "#FFFFFF" },
  });
  term.open($("t-host"));
  term.onData((d) => sendInput(d));         // typing straight into the terminal also works
  current = { id, term, es: null, cols: 120, rows: 36, phone: false, wasRunning: false };
  fit();
  renderTermHeader();
  connectTerm();
}

/// Ask the Mac to size this agent's terminal to the phone screen. If the Mac is using it, show it at Mac size.
async function requestPhoneSize() {
  if (!current) return;
  const a = agentById(current.id);
  if (!a || a.state !== "running") return;
  const cell = measureCell(phoneFont);
  const wrap = $("t-wrap");
  const cols = Math.floor((wrap.clientWidth - 8) / cell.w);
  const rows = Math.floor((wrap.clientHeight - 8) / cell.h);
  const id = current.id;
  const r = await api("/api/agents/" + id + "/size", { body: { cols, rows } }).catch(() => null);
  if (!current || current.id !== id || !r || !r.ok) return;
  current.phone = !!r.data.applied;
  resize(r.data.cols, r.data.rows);
  if (!current.phone && !current.toldMac) { current.toldMac = true; toast("In use on the Mac: showing it at the Mac's size", 2500); }
}

/// Width and height of one character cell at this font size.
function measureCell(px) {
  const s = el("span", "", "W".repeat(50));
  s.style.cssText = 'position:absolute;visibility:hidden;white-space:pre;font-family:ui-monospace,"SF Mono",Menlo,monospace;font-size:' + px + "px";
  document.body.append(s);
  const r = { w: s.getBoundingClientRect().width / 50, h: Math.ceil(px * 1.2) };
  s.remove();
  return r;
}

let sizeTimer = null;
function requestPhoneSizeSoon() { clearTimeout(sizeTimer); sizeTimer = setTimeout(requestPhoneSize, 250); }


function connectTerm() {
  if (!current) return;
  const c = current;
  const es = new EventSource("/api/agents/" + c.id + "/stream?t=" + encodeURIComponent(token));
  c.es = es;
  es.addEventListener("hello", (e) => { const h = JSON.parse(e.data); resize(h.cols, h.rows); requestPhoneSizeSoon(); });
  es.addEventListener("reset", (e) => {
    c.term.reset();
    if (e.data) { const s = JSON.parse(e.data); resize(s.cols, s.rows); }
  });
  es.addEventListener("size", (e) => { const s = JSON.parse(e.data); resize(s.cols, s.rows); });
  es.addEventListener("out", (e) => {
    const bin = atob(e.data), bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    const wrap = $("t-wrap");
    const atBottom = wrap.scrollTop + wrap.clientHeight >= wrap.scrollHeight - 30;
    c.term.write(bytes, () => { if (atBottom) wrap.scrollTop = wrap.scrollHeight; });
  });
  es.onerror = () => { $("t-sub").textContent = "reconnecting…"; };
  es.onopen = () => renderTermHeader();
}

function resize(cols, rows) {
  if (!current) return;
  current.cols = cols; current.rows = rows;
  current.term.resize(cols, rows);
  fit();
}

/// Phone-sized: the chosen font. Mac-sized: shrink the font to fit the width, or zoom and scroll sideways.
function fit() {
  if (!current) return;
  let size;
  if (current.phone) {
    size = phoneFont;
    $("t-zoom").textContent = phoneFont + "px";
  } else {
    const avail = $("t-wrap").clientWidth - 8;
    const fitSize = Math.max(5, Math.min(14, Math.floor((avail / current.cols) / 0.602 * 10) / 10));
    size = zoom || fitSize;
    $("t-zoom").textContent = zoom ? zoom + "px" : "Aa";
  }
  if (current.term.options.fontSize !== size) current.term.options.fontSize = size;
}
window.addEventListener("resize", () => { fit(); requestPhoneSizeSoon(); });
$("t-zoom").onclick = () => {
  if (current && current.phone) {
    const steps = [10, 11, 12, 13, 14];
    phoneFont = steps[(steps.indexOf(phoneFont) + 1) % steps.length];
    localStorage.setItem("agenthub.phoneFont", phoneFont);
    fit(); requestPhoneSizeSoon();
    toast("text " + phoneFont + "px", 1000);
    return;
  }
  const steps = [0, 9, 11, 13];
  zoom = steps[(steps.indexOf(zoom) + 1) % steps.length];
  localStorage.setItem("agenthub.zoom", zoom);
  fit();
  toast(zoom ? "text " + zoom + "px · scroll sideways" : "fit to width", 1200);
};

function closeTerm() {
  if (!current) return;
  if (current.es) current.es.close();
  current.term.dispose();
  current = null;
}

function renderTermHeader() {
  if (!current) return;
  const a = agentById(current.id);
  if (!a) { $("t-name").textContent = "agent removed"; return; }
  $("t-name").textContent = a.name;
  $("t-name").style.color = ACCENT[a.provider];
  const running = a.state === "running";
  $("t-sub").textContent = running ? (a.busy ? "working…" : "running · " + (a.title || a.folder)) :
                           a.state === "exited" ? "exited" + (a.exitCode != null ? " (" + a.exitCode + ")" : "") : "idle · " + a.folder;
  const act = $("t-action");
  act.textContent = running ? "stop" : "start";
  act.className = "pill " + (running ? "stop" : "start");
  $("t-idle").hidden = running;
  $("t-idle-msg").textContent = a.state === "exited" ? "The agent stopped." : a.providerName + " in " + a.folder;
  $("t-start").textContent = a.state === "exited" ? "restart" : "start";
  for (const b of document.querySelectorAll(".term-bottom button, #t-input")) b.disabled = !running;

  // Approval choices on screen → big buttons.
  const opts = running && a.options ? a.options : [];
  const box = $("t-options");
  const sig = JSON.stringify(opts);
  if (box.dataset.sig !== sig) {
    box.dataset.sig = sig;
    box.replaceChildren();
    for (const o of opts) {
      const b = el("button"); b.append(el("b", "", o.key), document.createTextNode(o.label));
      b.onclick = () => { sendInput(o.key); box.hidden = true; };
      box.append(b);
    }
  }
  box.hidden = !opts.length;

  if (running && !current.wasRunning) requestPhoneSizeSoon();     // just started: size it for the phone
  current.wasRunning = running;
}


async function agentAction(action) {
  if (!current) return;
  const r = await api("/api/agents/" + current.id + "/" + action, { body: {} });
  if (!r.ok) toast(r.data.error || action + " failed");
}

$("back").onclick = () => { closeTerm(); show("main"); };
$("t-action").onclick = () => {
  const a = current && agentById(current.id);
  if (a && a.state === "running") sheet("Stop " + a.name + "?", [["stop", "danger", () => agentAction("stop")]]);
  else agentAction("start");
};
$("t-restart").onclick = () => {
  const a = current && agentById(current.id);
  if (a) sheet("Restart " + a.name + "?", [["restart", "primary", () => agentAction("restart")]]);
};
$("t-start").onclick = () => {
  const a = current && agentById(current.id);
  agentAction(a && a.state === "exited" ? "restart" : "start");
};

async function sendInput(text) {
  if (!current || !text) return;
  const r = await api("/api/agents/" + current.id + "/input", { body: { text } }).catch(() => null);
  if (!r || !r.ok) toast((r && r.data.error) || "not sent: connection lost");
}

for (const b of document.querySelectorAll(".keys button")) {
  b.addEventListener("click", (e) => { e.preventDefault(); sendInput(KEYS[b.dataset.key]); });
}

const input = $("t-input");
input.addEventListener("input", () => { input.style.height = "auto"; input.style.height = Math.min(120, input.scrollHeight) + "px"; });
$("t-form").onsubmit = async (e) => {
  e.preventDefault();
  const text = input.value;
  if (!text) { sendInput("\r"); return; }
  input.value = ""; input.style.height = "auto";
  // Paste the text, then press Enter separately so TUIs treat it as a submit, not a newline in the paste.
  await sendInput(text.includes("\n") ? "\x1b[200~" + text + "\x1b[201~" : text);
  setTimeout(() => sendInput("\r"), 60);
};

// ---------- new agent

const TOOLS = ["claude", "codex", "antigravity", "copilot", "custom"];
let newTool = localStorage.getItem("agenthub.newTool") || "claude";

$("new-btn").onclick = openNew;
$("new-back").onclick = () => show("main");

async function openNew() {
  show("new");
  $("new-msg").textContent = "";
  renderNewTools();
  const r = await api("/api/folders").catch(() => null);
  const list = $("new-folders"); list.replaceChildren();
  const folders = r && r.ok ? r.data.folders : [];
  if (!$("new-folder").value && folders.length) $("new-folder").value = folders[0];
  for (const f of folders) {
    const d = el("div", f === $("new-folder").value ? "on" : "", f);
    d.onclick = () => { $("new-folder").value = f; for (const x of list.children) x.classList.toggle("on", x === d); };
    list.append(d);
  }
}

function renderNewTools() {
  const box = $("new-tools"); box.replaceChildren();
  for (const t of TOOLS) {
    const b = el("button", "tool" + (t === newTool ? " on" : ""), NAMES[t]);
    if (t === newTool) b.style.background = ACCENT[t];
    b.onclick = () => { newTool = t; localStorage.setItem("agenthub.newTool", t); renderNewTools(); };
    box.append(b);
  }
  $("new-cmd-wrap").hidden = newTool !== "custom";
}

$("new-go").onclick = async () => {
  $("new-go").disabled = true; $("new-msg").textContent = "";
  const r = await api("/api/agents", { body: { provider: newTool, folder: $("new-folder").value.trim(),
                                              name: $("new-name").value.trim(), command: $("new-cmd").value.trim() } })
    .catch(() => ({ ok: false, data: { error: "can't reach the Mac" } }));
  $("new-go").disabled = false;
  if (!r.ok) { $("new-msg").textContent = r.data.error || "couldn't create it"; return; }
  $("new-name").value = ""; $("new-cmd").value = "";
  state.agents.push(r.data);
  openTerm(r.data.id);
};

// ---------- more

$("forget").onclick = () => sheet("Remove this phone's access to Agent Hub?", [["forget this phone", "danger", async () => {
  await api("/api/devices/forget-me", { body: {} }).catch(() => null);
  unpaired("This phone was forgotten.");
}]]);

// ---------- start

document.addEventListener("visibilitychange", () => {
  // iOS drops connections in the background; reconnect when the page comes back.
  if (document.visibilityState === "visible" && token) {
    if (!events || events.readyState === 2) openEvents();
    if (current && (!current.es || current.es.readyState === 2)) { current.term.reset(); connectTerm(); }
  }
});

async function start() {
  show("main");
  const r = await api("/api/state").catch(() => null);
  if (!r) { $("conn").className = "conn bad"; toast("can't reach the Mac. Is Tailscale on?"); }
  else if (r.ok) { state = r.data; render(); }
  if (token) openEvents();
}

(function boot() {
  const m = location.hash.match(/pair=([A-Za-z0-9-]+)/);
  if (m) {
    history.replaceState(null, "", location.pathname);
    unpaired();
    $("pair-code").value = m[1].toUpperCase().replace(/^(.{4})(.+)$/, "$1-$2");
    pair(m[1]);
    return;
  }
  if (token) start(); else unpaired();
})();
