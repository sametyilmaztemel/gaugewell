"use strict";
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;

const UNKNOWN = "?";
const PERIODS = [["today", "Today"], ["week", "7 days"], ["month", "30 days"], ["all", "All"]];
const RANGES = [7, 14, 30, 60, 90, 120];
const PALETTE = ["#f08c2e", "#3b82f6", "#22a45d", "#a855f7", "#ec4899", "#14a3a8", "#d4a514", "#6366f1"];
const KINDS = [["claude", "Claude"], ["codex", "Codex"], ["opencodeGo", "OpenCode Go"], ["openrouter", "OpenRouter"], ["deepseek", "DeepSeek"]];
/** The server's part of the total. Not emails, so they cannot collide with an account. */
const WORKERS = "server:workers", API = "server:api";
const isKey = (kind) => kind !== "claude" && kind !== "codex";
const ZERO = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, messages: 0 };

let state = null;
/** What is open on the screen. Lives only as long as the window. */
const view = { settings: false, expanded: null, renaming: null, adding: null, waiting: null, notice: null, day: null, busy: false, removing: null, draft: "", choosing: false, picking: 0, worker: null, api: false, credit: false, asking: null, host: null };

// Small helpers

/** Makes an element. Text always goes in as text, never as HTML. */
function h(tag, attributes, ...children) {
  const svg = ["svg", "path", "rect", "line", "text", "circle", "g"].includes(tag);
  const element = svg ? document.createElementNS("http://www.w3.org/2000/svg", tag) : document.createElement(tag);
  for (const [key, value] of Object.entries(attributes || {})) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith("on")) element.addEventListener(key.slice(2), value);
    else if (key === "style") Object.assign(element.style, value);
    else if (key === "value") element.value = value;
    else element.setAttribute(key, value === true ? "" : value);
  }
  element.append(...children.flat(Infinity).filter((c) => c !== null && c !== undefined && c !== false));
  return element;
}
const sum = (t) => t.input + t.output + t.cacheRead + t.cacheWrite;
const fresh = (t) => t.input + t.output + t.cacheWrite;
const add = (a, b) => Object.fromEntries(Object.keys(ZERO).map((k) => [k, a[k] + b[k]]));
const clamp = (v, low, high) => Math.min(Math.max(v, low), high);

function short(count) {
  const digits = (v, d) => v.toLocaleString("en-GB", { maximumFractionDigits: d });
  if (count < 1e3) return String(count);
  if (count < 999500) return digits(count / 1e3, count < 99950 ? 1 : 0) + "K";
  if (count < 999.5e6) return digits(count / 1e6, count < 99.95e6 ? 1 : 0) + "M";
  return digits(count / 1e9, 2) + "B";
}
function until(seconds) {
  const minutes = Math.max(Math.floor((seconds - Date.now() / 1000) / 60), 0);
  return minutes >= 2880 ? `${Math.floor(minutes / 1440)} d` : minutes >= 60 ? `${Math.floor(minutes / 60)} h` : `${minutes} min`;
}
function money(value, currency) {
  if (currency) { try { return value.toLocaleString("en-GB", { style: "currency", currency }); } catch { /* not a known currency */ } }
  return value.toLocaleString("en-GB", { maximumFractionDigits: 2 }) + (currency ? ` ${currency}` : "");
}
const date = (day) => new Date(`${day}T12:00:00`);
const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const dayTitle = (day, options) => date(day).toLocaleDateString("en-GB", options);
const model = (id) => id.replace(/^claude-/, "");

const ICONS = {
  refresh: "M13 8a5 5 0 1 1-1.6-3.7M13 2v3h-3",
  settings: "M2 4.5h6M11 4.5h3M2 11.5h3M8 11.5h6M9.5 3v3M6.5 10v3",
  back: "M9.5 3.5 5 8l4.5 4.5",
};
const icon = (name) => h("svg", { viewBox: "0 0 16 16", "aria-hidden": "true" }, h("path", { d: ICONS[name] }));

// Data

const settings = () => state.settings;
const usage = (period) => state.summary?.periods[period] ?? {};
const claude = () => state.linked.filter((a) => a.kind === "claude");

/** Every account in a fixed order, hidden ones too, so that colours stay put. */
function allAccounts() {
  const names = new Set([...Object.keys(usage("all")), ...claude().map((a) => a.name), ...(state.desktop?.profiles ?? []).map((p) => p.account).filter(Boolean)]);
  const unknown = names.delete(UNKNOWN);
  return [...names].sort().concat(unknown ? [UNKNOWN] : []);
}
const isHidden = (account) => settings().hidden.includes(account);
const color = (account) => account === WORKERS ? "#a9825a" : account === API ? "#35c9b4" : account === UNKNOWN ? "#8e8e96" : PALETTE[allAccounts().indexOf(account) % PALETTE.length];
function title(account) {
  if (account === UNKNOWN) return "Unknown account";
  if (account === WORKERS) return "Server";
  if (account === API) return "API";
  return settings().names[account] || (account.includes("@") ? account : `New account (${account.slice(0, 4)})`);
}

async function change(part) {
  state.settings = { ...settings(), ...part };
  render();
  await attempt("change_settings", { part });
}
/** Runs a command and shows what it says when it fails. Returns whether it worked. */
async function attempt(name, data) {
  try { const answer = await invoke(name, data); if (typeof answer === "string") say(answer); return true; } catch (error) { say(error); return false; }
}
function say(text) { view.notice = text ? String(text) : null; render(); }

async function signIn(kind, email) {
  if (view.waiting) return;
  view.waiting = kind;
  view.adding = null;
  view.choosing = false;
  say(null);
  try {
    const name = await invoke("sign_in", { kind, email: email ?? null });
    view.notice = email && name !== email ? `The browser was signed in as ${name}, so that account was added.` : `Added ${name}.`;
  } catch (error) { view.notice = String(error); }
  view.waiting = null;
  await load();
}

async function addKey(kind) {
  if (view.busy || !view.draft.trim()) return;
  view.busy = true;
  say("Checking the key…");
  // The key stays in the field after a failure.
  try { const name = await invoke("add_key", { kind, key: view.draft }); view.adding = null; view.draft = ""; view.notice = `Added ${name}.`; }
  catch (error) { view.notice = String(error); }
  view.busy = false;
  await load();
}

/** Keeps an open list from being drawn away. */
const picking = { onpointerdown: () => { view.picking = Date.now(); }, onblur: () => { view.picking = 0; } };

/** A field whose text survives being drawn again. */
function field(attributes, enter, escape) {
  return h("input", { ...attributes, value: view.draft, oninput: (e) => { view.draft = e.target.value; },
    onkeydown: (e) => { if (e.key === "Enter") enter(); if (e.key === "Escape") { e.stopPropagation(); view.draft = ""; escape(); render(); } } });
}

// Pieces

function limitRow(window, isFast) {
  const left = clamp(100 - window.used, 0, 100);
  const colour = left <= 10 ? "var(--bad)" : isFast ? "var(--hurry)" : "var(--good)";
  return h("div", { class: "limit", title: isFast ? "At this pace the limit runs out before it resets." : null },
    h("span", { class: "soft cut", title: window.title }, window.title),
    h("div", { class: "bar" }, h("i", { style: { width: `${left}%`, background: colour } })),
    h("span", { class: "number" }, `${Math.floor(left)}% left`),
    h("span", { class: "number soft" }, window.resetsAt ? until(window.resetsAt) : ""));
}

function limits(account) {
  const rows = [];
  if (account.limits) {
    const now = Date.now() / 1000, { windows, amounts, readAt } = account.limits;
    // A limit that has reset since the reading says nothing about now.
    const current = windows.map((w, i) => [w, account.fast[i]]).filter(([w]) => (w.resetsAt ?? readAt + (w.duration ?? Infinity)) > now);
    rows.push(...current.map(([w, fast]) => limitRow(w, fast)));
    rows.push(...amounts.map((a) => h("div", { class: "row small" }, h("span", { class: "soft grow" }, a.title), h("span", { class: "number" }, money(a.value, a.currency)))));
    if ((current.length || amounts.length) && now - readAt > 660) rows.push(h("div", { class: "small warn" }, `Read ${Math.round((now - readAt) / 60)} minutes ago`));
  }
  if (account.problem) {
    rows.push(h("div", { class: "row small" }, h("span", { class: "warn grow" }, account.problem),
      account.needsLogin && !account.usesKey ? h("button", { class: "link", disabled: !!view.waiting, onclick: () => signIn(account.kind, account.kind === "claude" ? account.name : null) }, "Sign in…") : null));
  }
  if (!rows.length && !account.limits) rows.push(h("div", { class: "small faint" }, "Reading the limits…"));
  return rows;
}

/** The last limits that Claude Desktop noted itself, for an account that is not signed in here. */
function noted(account) {
  const limits_ = (state.desktop?.profiles ?? []).filter((p) => p.account === account && p.limits).map((p) => p.limits).sort((a, b) => b.readAt - a.readAt)[0];
  return limits_ ? limits({ limits: limits_, fast: [] }) : null;
}

function accountRow(account, tokens, models, largest) {
  const linked = claude().filter((a) => a.name === account), isOpen = view.expanded === account;
  const line = (name, count) => h("div", { class: "row small soft" }, h("span", { class: "grow cut" }, name), h("span", { class: "number" }, short(count)));
  // An email entered for an account that nothing names yet links it. Anything else is a name.
  const isOpenQuestion = !account.includes("@") && account !== UNKNOWN || Object.values(settings().typedEmails).includes(account);
  const save = async () => {
    const names = { ...settings().names }, name = view.draft.trim();
    if (isOpenQuestion && name.includes("@")) { if (await attempt("type_email", { account, email: name })) { Object.assign(view, { renaming: null, draft: "" }); await load(); } return; }
    if (name) names[account] = name; else delete names[account];
    Object.assign(view, { renaming: null, draft: "" });
    change({ names });
  };
  const rename = () => { Object.assign(view, { renaming: account, adding: null, credit: false, draft: settings().names[account] ?? "" }); render(); };
  let head;
  if (view.renaming === account) {
    head = h("div", { class: "row" }, field({ type: "text", placeholder: isOpenQuestion ? "Email or name" : "Account name", "aria-label": "Account name", "data-first": true }, save, () => { view.renaming = null; }), h("button", { class: "button", onclick: save }, "Save"));
  } else {
    head = h("button", { class: "row head", "aria-expanded": String(isOpen), onclick: () => { view.expanded = isOpen ? null : account; render(); } },
      h("span", { class: "dot", style: { background: color(account) } }),
      h("span", { class: "grow" }, h("div", { class: "cut" }, title(account)), settings().names[account] && account.includes("@") ? h("div", { class: "cut small soft" }, account) : null),
      h("span", { class: "number" }, short(sum(tokens))), h("span", { class: "turn" }, "❯"));
  }
  return h("div", { class: "account stack" }, head,
    h("div", { class: "bar" }, h("i", { style: { width: `${100 * sum(tokens) / largest}%`, background: color(account) } })),
    account === UNKNOWN ? null : h("div", { class: "inside stack" }, linked.map((a) => [linked.length > 1 ? h("div", { class: "small soft cut" }, [a.organization, a.limits?.plan].filter(Boolean).join(" · ")) : null, limits(a)]),
      linked.length ? null : noted(account),
      linked.length || account.includes("@") || view.renaming === account ? null : h("button", { class: "link small", title: "The email is unknown because this account has sent no message yet. It appears by itself after the first message or a sign-in.", onclick: rename }, "Enter its email…"),
      linked.length ? null : h("button", { class: "link small", disabled: !!view.waiting, onclick: () => signIn("claude", account.includes("@") ? account : null) }, "Sign in for live limits…")),
    isOpen ? h("div", { class: "inside stack" }, line("Output", tokens.output), line("Input", tokens.input), line("Cache writes", tokens.cacheWrite), line("Cache reads", tokens.cacheRead),
      Object.keys(models).length ? h("hr") : null, Object.entries(models).sort((a, b) => sum(b[1]) - sum(a[1])).map(([id, t]) => line(model(id), sum(t))),
      account === UNKNOWN ? h("div", { class: "small faint" }, "Sessions whose records do not name an account.") : h("button", { class: "link small", onclick: rename }, "Rename…")) : null);
}

/** The limits that have been read over time. Each belongs to a group: an account, or one organization or plan of it. */
function pastLimits() {
  const group = (l) => JSON.stringify([l.kind, l.account, l.part]), groups = new Map(state.limitDays.map((l) => [group(l), l]));
  const name = (l) => {
    const provider = KINDS.find(([k]) => k === l.kind)[1], base = l.kind === "claude" ? title(l.account) : l.account.startsWith(provider) ? l.account : `${provider} · ${l.account}`;
    const parts = [...groups.values()].filter((o) => o.kind === l.kind && o.account === l.account);
    if (parts.length < 2 || isKey(l.kind)) return base;
    const unnamed = parts.filter((o) => !o.partName).findIndex((o) => o.part === l.part);
    return `${base} · ${l.partName ?? `other ${l.kind === "codex" ? "plan" : "organization"}${unnamed ? ` ${unnamed + 1}` : ""}`}`;
  };
  return state.limitDays.map((l) => ({ ...l, group: group(l), owner: name(l) }));
}

function parsed(id) { try { return [...JSON.parse(id)]; } catch { return []; } }

/** Tokens or one limit per day. Pointing at a day shows its details. */
function chart(shown) {
  const count = settings().chartDays, today = date(state.today), past = pastLimits(), hasTokens = shown.length || state.server?.days.length;
  const days = Array.from({ length: count }, (_, i) => iso(new Date(today.getFullYear(), today.getMonth(), today.getDate() - count + 1 + i, 12)));
  const same = (l, [kind, account, , title]) => l.kind === kind && l.account === account && l.title === title, chosen = settings().chartLimit;
  // The organization may have become known, or changed, since the choice.
  const limit = past.find((l) => l.id === chosen) ?? (chosen ? past.find((l) => same(l, parsed(chosen))) : null) ?? (hasTokens ? null : past[0]);
  const { top, scale, label, bars: parts, details, side } = limit ? limitDays(limit, past) : tokenDays(shown, days);
  const width = 344, right = 36, plot = width - right, height = 84, step = plot / count, gap = count > 45 ? 1 : Math.min(step * 0.28, 8), every = Math.ceil(count / 5);
  const bars = h("g"), popup = h("div", { class: "popup", hidden: true });
  const svg = h("svg", { viewBox: `0 0 ${width} 108`, role: "img", "aria-label": `${label}, last ${count} days` });
  for (const part of [0, 0.5, 1]) {
    const y = height * (1 - part) + 6;
    svg.append(h("line", { x1: 0, x2: plot, y1: y, y2: y }), h("text", { x: width, y: y + 3, "text-anchor": "end" }, scale(top * part)));
  }
  days.forEach((day, index) => {
    const column = h("g", { "data-day": day });
    let y = height + 6;
    for (const [value, fill] of parts(day)) {
      // A limit that was read and not used is a thin line, unlike a day without a reading.
      const size = Math.max(height * value / top, limit ? 1.5 : 0);
      y -= size;
      column.append(h("rect", { x: index * step + gap / 2, y, width: Math.max(step - gap, 0.8), height: size, fill }));
    }
    bars.append(column);
    if (index % every === 0) svg.append(h("text", { x: index * step + gap / 2, y: 105 }, dayTitle(day, { day: "numeric", month: "short" })));
  });
  svg.append(bars);
  const point = (day) => {
    view.day = day;
    for (const column of bars.children) column.style.opacity = !day || column.dataset.day === day ? 1 : 0.35;
    popup.hidden = !day;
    if (!day) return;
    const [number, rows] = details(day);
    popup.replaceChildren(h("div", { class: "row" }, h("b", { class: "grow" }, dayTitle(day, { weekday: "short", day: "numeric", month: "short" })), h("b", { class: "number" }, number)), ...rows);
    popup.style.left = `${clamp((days.indexOf(day) + 0.5) * step - 122, 0, width - 244)}px`;
  };
  const wrap = h("div", { class: "chart",
    onpointermove: (e) => { const box = svg.getBoundingClientRect(), x = (e.clientX - box.left) * width / box.width; point(x >= 0 && x < plot && e.clientY >= box.top ? days[Math.floor(x / step)] : null); },
    onpointerleave: () => point(null) }, svg, popup);
  if (view.day && days.includes(view.day)) queueMicrotask(() => point(view.day));
  // The current Codex plan is chosen as such, so that the chart follows to the next one. An earlier plan is chosen by its name.
  const follows = (l) => l.kind === "codex" && l.isLinked && past.filter((o) => o.isLinked && same(o, [l.kind, l.account, , l.title])).length === 1;
  const option = (l) => h("option", { value: follows(l) ? JSON.stringify([l.kind, l.account, null, l.title]) : l.id, selected: l === limit }, l.title);
  return h("section", { class: "stack" }, h("div", { class: "row small soft" },
    past.length ? h("select", { "aria-label": "Chart of", ...picking, onchange: (e) => { view.picking = 0; change({ chartLimit: e.target.value }); } }, hasTokens ? h("option", { value: "", selected: !limit }, "Tokens") : null,
      [...new Map(past.map((l) => [l.group, l.owner]))].map(([group, owner]) => h("optgroup", { label: owner }, past.filter((l) => l.group === group).map(option)))) : null,
    h("select", { "aria-label": "Chart range", ...picking, onchange: (e) => { view.picking = 0; change({ chartDays: Number(e.target.value) }); } }, RANGES.map((r) => h("option", { value: r, selected: r === count }, `Last ${r} days`))),
    side), wrap);
}

function tokenDays(shown, days) {
  const byDay = new Map(days.map((d) => [d, []])), order = [...shown, WORKERS, API];
  for (const item of [...(state.summary?.days ?? []), ...(state.server?.days ?? [])]) if (order.includes(item.account)) byDay.get(item.day)?.push(item);
  const total = (list) => list.reduce((a, item) => a + sum(item.tokens), 0);
  const largest = Math.max(...days.map((d) => total(byDay.get(d))), 1), power = 10 ** Math.floor(Math.log10(largest));
  return {
    label: "Tokens per day", scale: short, top: [1, 2, 5, 10].map((m) => m * power).find((v) => v >= largest),
    bars: (day) => [...byDay.get(day)].sort((a, b) => order.indexOf(a.account) - order.indexOf(b.account)).map((item) => [sum(item.tokens), color(item.account)]),
    details: (day) => {
      const list = [...byDay.get(day)].sort((a, b) => sum(b.tokens) - sum(a.tokens)), all = list.reduce((a, item) => add(a, item.tokens), ZERO);
      return [short(sum(all)), list.length ? [h("div", { class: "soft" }, `New ${short(fresh(all))} · From cache ${short(all.cacheRead)}`), h("hr"),
        ...list.map((item) => h("div", { class: "row" }, h("span", { class: "dot", style: { background: color(item.account) } }), h("span", { class: "grow cut" }, title(item.account)), h("span", { class: "number" }, short(sum(item.tokens)))))]
        : [h("div", { class: "soft" }, "No use")]];
    },
    side: h("span", { class: "number grow end", title: "Total of the days in the chart" }, short(days.reduce((a, d) => a + total(byDay.get(d)), 0))),
  };
}

/** The highest share of a limit that was used on each day. */
function limitDays(limit, past) {
  // Less than one percent left is shown as none in the rows above too.
  const isOut = (d) => d.used > 99, text = (d) => isOut(d) ? "used up" : `${Math.round(d.used)}% used`;
  const clock = (d) => new Date(d.at * 1000).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
  const fill = limit.kind === "claude" && allAccounts().includes(limit.account) ? color(limit.account) : "var(--link)";
  return {
    label: `Highest use of the limit ${limit.title} per day, ${limit.owner}`, scale: (v) => `${v}%`, top: 100,
    bars: (day) => limit.days[day] ? [[limit.days[day].used, isOut(limit.days[day]) ? "var(--bad)" : fill]] : [],
    details: (day) => {
      const used = limit.days[day], others = past.filter((l) => l !== limit && l.group === limit.group && l.days[day]);
      return [used ? text(used) : "", [h("div", { class: "soft" }, used ? `${limit.title} · highest at ${clock(used)}` : `${limit.title} · not read on this day`),
        others.length ? h("hr") : null, ...others.map((l) => h("div", { class: "row" }, h("span", { class: "grow cut" }, l.title), h("span", { class: "number" }, text(l.days[day]))))].filter(Boolean)];
    },
    side: h("span", { class: "grow cut end", title: `${limit.owner}: the highest share used on each day. Red is a day on which the limit was used up.` }, limit.owner),
  };
}

function addAccount() {
  const pick = (kind) => { Object.assign(view, { notice: null, choosing: false }); if (isKey(kind)) { Object.assign(view, { adding: kind, renaming: null, credit: false, draft: "" }); render(); } else signIn(kind); };
  const rows = [h("div", { class: "head-line" }, h("h2", {}, "Other providers"),
    h("button", { class: "button small", "aria-expanded": String(view.choosing), disabled: !!view.waiting || view.busy, onclick: () => { view.choosing = !view.choosing; Object.assign(view, { adding: null, credit: false }); render(); } }, "Add account"))];
  if (view.choosing) rows.push(h("div", { class: "choices" }, KINDS.map(([kind, name]) => h("button", { class: "button small", onclick: () => pick(kind) }, name, h("span", { class: "soft" }, isKey(kind) ? " · API key" : " · browser")))));
  if (view.waiting) rows.push(h("div", { class: "row small" }, h("span", { class: "spin" }), h("span", { class: "grow" }, `Waiting for the ${KINDS.find(([k]) => k === view.waiting)[1]} sign-in in your browser…`), h("button", { class: "link", onclick: () => invoke("cancel_sign_in") }, "Cancel")));
  if (view.adding) {
    const kind = view.adding, name = KINDS.find(([k]) => k === kind)[1];
    const cancel = () => { Object.assign(view, { adding: null, draft: "" }); };
    rows.push(h("div", { class: "row" }, field({ type: "password", placeholder: `${name} API key`, "aria-label": `${name} API key`, autocomplete: "off", "data-first": true }, () => addKey(kind), cancel),
      h("button", { class: "button", disabled: view.busy, onclick: () => addKey(kind) }, "Add"), h("button", { class: "button", onclick: () => { cancel(); render(); } }, "Cancel")));
  }
  return rows;
}

function providers() {
  const others = state.linked.filter((a) => a.kind !== "claude");
  return h("section", { class: "stack" }, addAccount(), others.length ? null : h("div", { class: "small faint" }, "None yet"),
    others.map((a) => h("div", { class: "provider stack small" }, h("div", { class: "row" }, h("span", { class: "cut" }, a.usesKey || a.name === a.title ? a.name : `${a.title} · ${a.name}`), a.limits?.plan ? h("span", { class: "soft" }, a.limits.plan) : null), limits(a))));
}

// Server

const row = (name, value, kind = "") => h("div", { class: `row small ${kind}` }, h("span", { class: "grow cut" }, name), h("span", { class: "number" }, value));
const ranks = (list) => list.map((r) => row(model(r.name), short(r.total), "soft"));

function serverPart(period) {
  const { host, status, problem } = state.server;
  return h("section", { class: "stack" },
    h("div", { class: "head-line" }, h("h2", { class: "cut" }, `Server · ${host}`), status ? h("span", { class: `small ${status.paused ? "warn" : "soft"}` }, status.paused ? "Paused" : `${status.workers} of ${status.workerLimit} workers`) : null),
    status ? [...status.accounts].sort((a, b) => b.isLead - a.isLead).map((a) => worker(a, period)) : problem ? null : h("div", { class: "row small" }, h("span", { class: "spin" }), "Reading the server…"),
    status && period === "all" ? h("div", { class: "small faint" }, "Each account's figure covers 30 days. The total above keeps older days too.") : null,
    status && !status.counts ? h("div", { class: "small warn" }, "Not in the total yet: install the newer ekip-ozet on the server.") : null,
    problem ? h("div", { class: "small warn" }, problem) : null);
}

function worker(account, period) {
  const use = account.usage[period === "all" ? "month" : period] ?? { total: 0, messages: 0, roles: [], models: [] }, isOpen = view.worker === account.slot;
  const days = account.loginDays, roles = use.roles.some((r) => r.name !== "other") ? use.roles : [];
  return h("div", { class: "provider stack" },
    h("button", { class: "row head small", "aria-expanded": String(isOpen), onclick: () => { view.worker = isOpen ? null : account.slot; render(); } },
      h("span", { class: "dot", style: { background: account.running ? "var(--good)" : "var(--fill)" } }), h("span", {}, account.isLead ? "Lead" : `Worker ${account.slot}`), h("span", { class: "grow cut soft" }, account.email ? title(account.email) : "Not signed in"), h("span", { class: "number" }, short(use.total)), h("span", { class: "turn" }, "❯")),
    h("div", { class: "inside stack" },
      account.needsLogin ? h("div", { class: "small warn" }, "Sign-in needed on the server") : days !== null ? h("div", { class: "small warn" }, days === 0 ? "The sign-in ends today" : `The sign-in ends in ${days} ${days === 1 ? "day" : "days"}`) : null,
      account.limits ? limits(account) : account.needsLogin ? null : h("div", { class: "small soft" }, "Limits could not be read"),
      isOpen ? [roles.map((r) => row(r.name[0].toUpperCase() + r.name.slice(1), short(r.total), "soft")), roles.length ? h("hr") : null, ranks(use.models), use.messages ? null : h("div", { class: "small soft" }, "No use in this period")] : null));
}

const dollars = (value) => value.toLocaleString("en-US", { style: "currency", currency: "USD" });

/** What the API key on the server used and cost, and what is left of the credit. */
function apiPart(period) {
  const { status, periods, hasApi, credit } = state.server, lead = status?.lead, use = periods[period];
  if (!hasApi && !lead) return null;
  const save = async () => { if (!view.draft.trim() || view.busy) return; const sent = view.draft; view.busy = true; say("Reading the server…"); const ok = await attempt("set_credit", { amount: sent }); view.busy = false; if (ok) { view.notice = null; if (view.credit && view.draft === sent) Object.assign(view, { credit: false, draft: "" }); } await load(); };
  const ask = () => { Object.assign(view, { credit: true, adding: null, renaming: null, draft: "" }); render(); };
  const low = credit && credit.left <= credit.amount * 0.1;
  return h("section", { class: "stack" },
    h("button", { class: "row head small", "aria-expanded": String(view.api), onclick: () => { view.api = !view.api; render(); } },
      h("span", { class: "dot", style: { background: lead?.running ? "var(--good)" : "var(--fill)" } }), h("span", {}, "Claude API"), h("span", { class: "grow soft" }, lead ? "Lead" : "Not in use now"), h("span", { class: "number" }, short(sum(use.apiShown))), h("span", { class: "turn" }, "❯")),
    h("div", { class: "inside stack" },
      lead?.needsLogin ? h("div", { class: "small warn" }, "The API key is missing on the server") : null,
      row("Spent", `about ${dollars(use.cost)}`),
      view.credit ? [h("div", { class: "row" }, field({ type: "text", placeholder: "Balance in dollars", "aria-label": "Balance in dollars", "data-first": true }, save, () => { view.credit = false; }), h("button", { class: "button", disabled: view.busy, onclick: save }, "Save"),
          credit ? h("button", { class: "button", onclick: async () => { Object.assign(view, { credit: false, draft: "" }); await attempt("set_credit", { amount: null }); await load(); } }, "Remove") : null, h("button", { class: "button", onclick: () => { Object.assign(view, { credit: false, draft: "" }); render(); } }, "Cancel")),
        h("div", { class: "small soft" }, "It is in the Claude Console, under Billing.")]
        : credit ? [h("div", { class: "row small", title: `${dollars(credit.amount)} entered, less what the lead has spent since. Enter it again after buying credit.` }, h("span", {}, "Balance left"), h("button", { class: "link grow", onclick: ask }, "Edit…"), h("span", { class: `number ${low ? "warn" : ""}` }, credit.left > 0 ? `about ${dollars(credit.left)}` : "used up")),
          h("div", { class: "bar" }, h("i", { style: { width: `${clamp(100 * credit.left / (credit.amount || 1), 0, 100)}%`, background: low ? "var(--hurry)" : color(API) } }))]
        : status && !status.counts ? null : h("button", { class: "link small", title: "Anthropic does not let apps read the balance. Enter it once and it is counted down from there.", onclick: ask }, "Enter the balance…"),
      status?.apiRead === false ? h("div", { class: "small warn" }, "The latest use could not be read just now") : null,
      status?.unpriced.length ? h("div", { class: "small warn" }, `Without the cost of ${status.unpriced.map(model).join(", ")}, whose price is not known.`) : null,
      view.api ? [row("Output", short(use.apiShown.output), "soft"), row("Input", short(use.apiShown.input), "soft"), row("Cache writes", short(use.apiShown.cacheWrite), "soft"), row("Cache reads", short(use.apiShown.cacheRead), "soft"), use.models.length ? h("hr") : null, ranks(use.models)] : null));
}

// Claude Desktop profiles

const canUpdate = (p) => p.running && (!!state.desktop.pending || p.needsRestart);

function profilesPart() {
  const { profiles, stage, notice, checking } = state.desktop;
  return h("section", { class: "stack", id: "profiles" },
    h("div", { class: "head-line" }, h("h2", {}, "Claude profiles"), h("button", { class: "link small", disabled: checking || !!stage, onclick: () => attempt("check_claude") }, checking ? "Checking…" : "Check for Claude updates")),
    stage ? h("div", { class: "row small" }, h("span", { class: "spin" }), stage) : notice ? h("div", { class: "row small" }, h("span", { class: "grow soft" }, notice), h("button", { class: "button", onclick: () => invoke("dismiss_notice") }, "OK")) : null,
    profiles.map((p) => [h("div", { class: "row small" }, h("span", { class: "dot", style: { background: p.running ? "var(--good)" : "var(--fill)" } }),
      h("span", { class: "grow" }, h("div", {}, p.label), h("div", { class: "cut soft" }, p.account ? title(p.account) : "Not signed in"), p.version ? h("div", { class: canUpdate(p) ? "warn" : "faint" }, canUpdate(p) ? `${p.version} · update available` : p.version) : null),
      canUpdate(p) ? h("button", { class: "button", disabled: !!stage, "aria-label": `Update ${p.label}`, onclick: () => { view.asking = [p.id, "update"]; render(); } }, "Update") : null,
      p.running ? h("button", { class: "button", disabled: !!stage, "aria-label": `Close ${p.label}`, onclick: () => { view.asking = [p.id, "close"]; render(); } }, "Close")
        : h("button", { class: "button", disabled: !!stage, "aria-label": `Open ${p.label}`, onclick: () => attempt("open_profile", { id: p.id }) }, "Open")),
      view.asking?.[0] === p.id && p.running && !stage ? question(p, view.asking[1]) : null]),
    h("button", { class: "link small", disabled: !!stage, title: "Another Claude window with a sign-in of its own", onclick: () => attempt("create_profile") }, "New profile…"));
}

function question(profile, action) {
  const all = action === "update" && !profile.needsRestart, open = state.desktop.profiles.filter((p) => p.running);
  const go = () => { view.asking = null; render(); attempt(action === "close" ? "close_profile" : "update_profile", { id: profile.id, ...(action === "update" ? { agreed: open.map((p) => p.id) } : {}) }); };
  return h("div", { class: "card small stack" }, h("b", {}, action === "close" ? `Close ${profile.label}?` : all ? "Update Claude?" : `Restart ${profile.label}?`),
    h("div", {}, `${all ? `All profiles share one app, so all of these close and reopen: ${open.map((p) => p.label).join(", ")}. ` : ""}Work still running in them may be cut off.`),
    h("div", { class: "row" }, h("button", { class: "button", onclick: go }, action === "close" ? "Close" : "Update"), h("button", { class: "button", onclick: () => { view.asking = null; render(); } }, "Cancel")));
}

function usagePage() {
  const period = settings().period, accounts = allAccounts().filter((a) => !isHidden(a)), used = usage(period);
  const tokens = (a) => used[a]?.tokens ?? ZERO, own = accounts.reduce((a, name) => add(a, tokens(name)), ZERO);
  const server = state.server?.periods[period], total = server ? add(own, add(server.workers, server.api)) : own;
  let rows = accounts.filter((a) => a !== UNKNOWN || used[a]);
  if (settings().sortsByUse) rows = [...rows].sort((a, b) => sum(tokens(b)) - sum(tokens(a)));
  const largest = Math.max(...rows.map((a) => sum(tokens(a))), 1);
  return [
    updateCard(),
    state.desktop?.pending ? h("div", { class: "card small" }, h("b", {}, `Claude ${state.desktop.pending} is ready to install`), h("div", { class: "soft" }, "Until it is installed, idle windows may close by themselves. Update from the profiles below.")) : null,
    settings().knowsTray ? null : h("div", { class: "card row" }, h("span", { class: "grow" }, state.system === "macos" ? "Gaugewell stays in the menu bar, at the top of the screen." : state.system === "linux" ? "Gaugewell keeps running when you close this window. Open it again from its tray icon or, if your desktop shows none, from the list of apps." : "Gaugewell stays in the tray, next to the clock. If you don't see its icon, look behind the small arrow there."), h("button", { class: "button", onclick: () => change({ knowsTray: true, lastVersion: state.version }) }, "OK")),
    h("header", {}, h("div", { class: "row" }, h("div", { class: "total grow" }, short(sum(total)), h("small", {}, "tokens")), state.scanning ? h("span", { class: "spin" }) : null),
      h("div", { class: "small soft", title: "New: input, output and first writes to the cache. From cache: conversation history that is read again every turn." }, `New ${short(fresh(total))} · From cache ${short(total.cacheRead)}`),
      server ? h("div", { class: "small soft", title: "The parts of the total: the accounts below, the accounts on the server, and what the API key used." }, `${state.system === "macos" ? "Mac" : "This computer"} ${short(sum(own))} · Server ${short(sum(server.workers))} · API ${short(sum(server.api))}`) : null),
    h("div", { class: "segments" }, PERIODS.map(([id, name]) => h("button", { "aria-pressed": String(id === period), onclick: () => change({ period: id }) }, name))),
    rows.length ? h("section", {}, rows.map((a) => accountRow(a, tokens(a), used[a]?.models ?? {}, largest)))
      : allAccounts().length ? h("div", { class: "small soft" }, accounts.length ? "No use in this period." : "No accounts to show. Turn one on in Settings.")
      : h("div", { class: "card small stack" }, h("div", {}, "No Claude Code records on this computer yet."), h("div", { class: "soft" }, "Tokens appear once you use Claude Code or the Code tab of the Claude app here. Chats on claude.ai leave no records."),
        h("button", { class: "link", disabled: !!view.waiting, onclick: () => signIn("claude") }, "Sign in to Claude for its limits…")),
    settings().showsChart && (accounts.length || state.server?.days.length || state.limitDays.length) ? chart(accounts) : null,
    state.server ? serverPart(period) : null,
    state.server ? apiPart(period) : null,
    // A sign-in under way has its cancel button here.
    settings().showsProviders || view.waiting || view.adding ? providers() : null,
    state.desktop && (settings().showsProfiles || state.desktop.stage || state.desktop.pending || state.desktop.notice) ? profilesPart() : null,
  ];
}

/** A newer version, its download, or that it has just been installed. */
function updateCard() {
  const { version, progress, installing, problem, checking } = state.update, last = settings().lastVersion;
  const card = (text, button) => h("div", { class: "card row" }, h("span", { class: "grow" }, text), button);
  if (installing) return card("Installing the update. Gaugewell starts again by itself.", h("span", { class: "spin" }));
  if (progress !== null) return card(`Downloading Gaugewell ${version}… ${progress}%`, h("span", { class: "spin" }));
  if (version) return h("div", { class: "card stack" }, h("div", { class: "row" }, h("span", { class: "grow" }, `Gaugewell ${version} is ready to install.`), h("button", { class: "button", disabled: checking || !!state.desktop?.stage, onclick: () => invoke("install_update") }, "Update")), problem ? h("div", { class: "small warn" }, problem) : null);
  if (settings().knowsTray && last && last !== state.version) return card(`Gaugewell was updated to ${state.version}.`, h("button", { class: "button", onclick: () => change({ lastVersion: state.version }) }, "OK"));
  return null;
}

function serverSettings() {
  const host = settings().serverHost, text = view.host ?? host;
  const save = async () => { if (await attempt("set_server", { host: text })) { view.host = null; await load(); } };
  return h("section", { class: "stack" }, h("h2", {}, "Server"),
    h("div", { class: "row" }, h("input", { type: "text", value: text, placeholder: "SSH host, for example my-server", "aria-label": "SSH host", oninput: (e) => { view.host = e.target.value; document.querySelector("#save-host").disabled = e.target.value.trim() === host; }, onkeydown: (e) => { if (e.key === "Enter") save(); } }),
      h("button", { class: "button", id: "save-host", disabled: text.trim() === host, onclick: save }, "Save")),
    h("div", { class: "small soft" }, "Adds the worker accounts and the API use of that host. It needs the ekip-ozet command there. Leave it empty to hide them."));
}

function updateSettings() {
  const { checking, version, problem, isLatest, progress, installing } = state.update;
  const text = checking ? "Looking…" : problem ?? (version ? `Gaugewell ${version} is available.` : isLatest ? "Gaugewell is up to date." : `This is version ${state.version}.`);
  return h("section", { class: "stack" }, h("h2", {}, "Updates"),
    h("label", { class: "row" }, h("input", { type: "checkbox", checked: settings().looksForUpdates, onchange: (e) => change({ looksForUpdates: e.target.checked }) }), "Look for updates once a day"),
    state.update.asksPassword ? null : h("label", { class: "row" }, h("input", { type: "checkbox", checked: settings().installsUpdates, disabled: !settings().looksForUpdates, onchange: (e) => change({ installsUpdates: e.target.checked }) }), "Install them by itself while this panel is closed"),
    h("div", { class: "row small" }, h("span", { class: `grow ${problem && !checking ? "warn" : "soft"}` }, text),
      version ? h("button", { class: "button", disabled: checking || progress !== null || installing || !!state.desktop?.stage, onclick: () => { open(false); invoke("install_update"); } }, "Update") : h("button", { class: "button", disabled: checking, onclick: () => invoke("look_for_update") }, "Check for updates")));
}

function settingsPage() {
  const toggle = (name, text) => h("label", { class: "row" }, h("input", { type: "checkbox", checked: settings()[name], onchange: (e) => change({ [name]: e.target.checked }) }), text);
  const remove = async (id) => { view.removing = null; try { await invoke("remove_account", { id }); } catch (error) { view.notice = String(error); } await load(); };
  const known = allAccounts(), shownLinked = state.linked, beside = state.system === "macos" ? "In the menu bar" : "Beside the tray icon";
  return [
    h("section", { class: "stack" }, h("h2", {}, "Panel"), state.system !== "windows" ? h("label", { class: "row" }, h("span", { class: "grow" }, beside), h("select", { "aria-label": beside, ...picking, onchange: (e) => { view.picking = 0; change({ menuBar: e.target.value }); } },
      [["today", "Tokens today"], ["week", "Tokens, 7 days"], ["month", "Tokens, 30 days"], ["limit", "Lowest limit"], ["none", "Icon only"]].map(([id, text]) => h("option", { value: id, selected: id === settings().menuBar }, text)))) : null,
      toggle("sortsByUse", "Most used account first"), toggle("showsChart", "Chart of tokens and limits"), toggle("showsProviders", "Other providers"), state.desktop ? toggle("showsProfiles", "Claude profiles") : null,
      state.desktop?.profiles.length > 1 ? toggle("syncsSsh", "Same SSH hosts in all Claude profiles") : null,
      h("label", { class: "row" }, h("input", { type: "checkbox", checked: state.autostart, onchange: async (e) => { try { await invoke("autostart", { on: e.target.checked }); } catch (error) { view.notice = String(error); } await load(); } }), "Start when I sign in to this computer")),
    known.length ? h("section", { class: "stack" }, h("h2", {}, "Shown in the total"), known.map((a) => h("label", { class: "row" },
      h("input", { type: "checkbox", checked: !isHidden(a), onchange: (e) => change({ hidden: e.target.checked ? settings().hidden.filter((n) => n !== a) : [...settings().hidden, a] }) }), h("span", { class: "cut" }, title(a))))) : null,
    h("section", { class: "stack" }, h("h2", {}, "Sign-ins and keys"), shownLinked.length ? null : h("div", { class: "small faint" }, "None yet"),
      shownLinked.map((a) => h("div", { class: "stack" }, h("div", { class: "row" }, h("span", { class: "grow" }, h("div", { class: "cut" }, a.name), h("div", { class: "small soft" }, a.existing ? `${a.title} · signed in outside Gaugewell` : a.usesKey ? "API key" : `${a.title} · signed in here`)),
        h("button", { class: "button", disabled: !!view.waiting, onclick: () => { view.removing = a.id; render(); } }, "Remove")),
        view.removing === a.id ? h("div", { class: "card small stack" }, h("div", {}, a.existing ? "Take it off the list? You stay signed in to the tool itself." : a.usesKey ? "Delete this API key from this computer?" : "Sign this account out of Gaugewell? Its token history stays."),
          h("div", { class: "row" }, h("button", { class: "button", onclick: () => remove(a.id) }, "Remove"), h("button", { class: "button", onclick: () => { view.removing = null; render(); } }, "Cancel"))) : null)),
      h("button", { class: "link small", onclick: async () => { await invoke("find_existing"); say("Looking for Claude Code and Codex sign-ins on this computer…"); } }, "Look for existing sign-ins again")),
    serverSettings(),
    updateSettings(),
    h("section", { class: "row small faint" }, h("span", { class: "grow" }, `Gaugewell ${state.version} · not affiliated with Anthropic or OpenAI`), h("button", { class: "button", onclick: () => attempt("quit") }, "Quit")),
  ];
}

// Drawing

const content = document.querySelector("#content"), footer = document.querySelector("#footer");

/** Finds a control again after everything was drawn anew: the same kind with the same words, in the same place among those. */
const words = (e) => e.getAttribute("aria-label") || e.closest("label")?.textContent || e.textContent;
const controls = () => [...document.querySelectorAll("button, input, select")];
function place(element) {
  if (!element?.matches?.("button, input, select")) return null;
  const same = (e) => e.tagName === element.tagName && words(e) === words(element), text = words(element), tag = element.tagName;
  return { tag, text, index: controls().filter(same).indexOf(element), range: element.type === "text" || element.type === "password" ? [element.selectionStart, element.selectionEnd] : null };
}
function focusAgain(spot) {
  const element = spot && controls().filter((e) => e.tagName === spot.tag && words(e) === spot.text)[spot.index];
  element?.focus({ preventScroll: true });
  if (element && spot.range) element.setSelectionRange(...spot.range);
}

function render() {
  if (!state) return;
  // Drawing again would close the list that is open.
  if (Date.now() - view.picking < 15000) return;
  const spot = place(document.activeElement), hadField = !!document.querySelector("[data-first]");
  const scroll = content.scrollTop;
  const loading = !state.summary && !state.problems.length;
  const page = view.settings ? settingsPage() : loading ? [h("div", { class: "row" }, h("span", { class: "spin" }), "Reading your history for the first time…")] : usagePage();
  const notes = [...state.problems.map((p) => h("div", { class: "small warn" }, p)), h("div", { class: "small soft", id: "notice", "aria-live": "polite" }, view.notice)];
  content.replaceChildren(...[...page, ...notes].flat().filter(Boolean));
  content.scrollTop = scroll;
  footer.replaceChildren(
    view.settings ? h("button", { class: "icon", title: "Back", "aria-label": "Back", onclick: () => open(false) }, icon("back")) : h("span", {}, state.scannedAt ? `Updated ${new Date(state.scannedAt * 1000).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" })}` : ""),
    h("span", { class: "grow", style: { flex: 1 } }),
    h("button", { class: "icon", title: "Refresh", "aria-label": "Refresh", onclick: () => invoke("refresh") }, icon("refresh")),
    h("button", { class: "icon", title: "Settings", "aria-label": "Settings", "aria-pressed": String(view.settings), onclick: () => open(!view.settings) }, icon("settings")));
  const first = document.querySelector("[data-first]");
  if (first && !hadField) first.focus(); else focusAgain(spot);
  fit();
}

function open(settingsPage) {
  Object.assign(view, { settings: settingsPage, notice: null, renaming: null, adding: null, removing: null, choosing: false, credit: false, asking: null, host: null, draft: "", day: null });
  content.scrollTop = 0;
  render();
}

let fitted = 0;
/** The window is as tall as its content, as far as the screen allows. */
function fit() {
  const style = getComputedStyle(content), last = [...content.children].at(-1);
  const inner = last ? last.getBoundingClientRect().bottom - content.getBoundingClientRect().top + content.scrollTop : 0;
  const height = Math.ceil(inner + parseFloat(style.paddingBottom) + footer.offsetHeight);
  if (height !== fitted) { fitted = height; invoke("fit", { height, page: [innerWidth, innerHeight] }); }
}

async function load() { state = await invoke("snapshot"); render(); }

document.addEventListener("keydown", (e) => {
  if (e.key === "Escape") { if (view.settings) open(false); else invoke("hide"); }
  if ((e.ctrlKey || e.metaKey) && e.key === "r") { e.preventDefault(); invoke("refresh"); }
  if ((e.ctrlKey || e.metaKey) && e.key === ",") { e.preventDefault(); open(!view.settings); }
});
document.addEventListener("contextmenu", (e) => { if (!e.target.matches("input")) e.preventDefault(); });
// Limits count down while the panel stays open.
setInterval(() => { if (!document.hidden) render(); }, 30000);
listen("changed", load);
load();
