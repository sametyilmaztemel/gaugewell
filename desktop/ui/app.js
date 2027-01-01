"use strict";
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;

const UNKNOWN = "?";
const PERIODS = [["today", "Today"], ["week", "7 days"], ["month", "30 days"], ["all", "All"]];
const RANGES = [7, 14, 30, 60, 90, 120];
const PALETTE = ["#f08c2e", "#3b82f6", "#22a45d", "#a855f7", "#ec4899", "#14a3a8", "#d4a514", "#6366f1"];
const KINDS = [["claude", "Claude"], ["codex", "Codex"], ["opencodeGo", "OpenCode Go"], ["openrouter", "OpenRouter"], ["deepseek", "DeepSeek"]];
const isKey = (kind) => kind !== "claude" && kind !== "codex";
const ZERO = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, messages: 0 };

let state = null;
/** What is open on the screen. Lives only as long as the window. */
const view = { settings: false, expanded: null, renaming: null, adding: null, waiting: null, notice: null, day: null, busy: false, removing: null, draft: "", choosing: false, picking: 0 };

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
  const names = new Set([...Object.keys(usage("all")), ...claude().map((a) => a.name)]);
  const unknown = names.delete(UNKNOWN);
  return [...names].sort().concat(unknown ? [UNKNOWN] : []);
}
const isHidden = (account) => settings().hidden.includes(account);
const color = (account) => account === UNKNOWN ? "#8e8e96" : PALETTE[allAccounts().indexOf(account) % PALETTE.length];
function title(account) {
  if (account === UNKNOWN) return "Unknown account";
  return settings().names[account] || (account.includes("@") ? account : `New account (${account.slice(0, 4)})`);
}

async function change(part) {
  state.settings = { ...settings(), ...part };
  render();
  try { await invoke("set_settings", { settings: state.settings }); } catch (error) { say(error); }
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
    if (kind === "claude" && isHidden(name)) await change({ hidden: settings().hidden.filter((n) => n !== name) });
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

function accountRow(account, tokens, models, largest) {
  const linked = claude().filter((a) => a.name === account), isOpen = view.expanded === account;
  const line = (name, count) => h("div", { class: "row small soft" }, h("span", { class: "grow cut" }, name), h("span", { class: "number" }, short(count)));
  const save = () => { const names = { ...settings().names }, name = view.draft.trim(); if (name) names[account] = name; else delete names[account]; Object.assign(view, { renaming: null, draft: "" }); change({ names }); };
  let head;
  if (view.renaming === account) {
    head = h("div", { class: "row" }, field({ type: "text", placeholder: "Account name", "aria-label": "Account name", "data-first": true }, save, () => { view.renaming = null; }), h("button", { class: "button", onclick: save }, "Save"));
  } else {
    head = h("button", { class: "row head", "aria-expanded": String(isOpen), onclick: () => { view.expanded = isOpen ? null : account; render(); } },
      h("span", { class: "dot", style: { background: color(account) } }),
      h("span", { class: "grow" }, h("div", { class: "cut" }, title(account)), settings().names[account] && account.includes("@") ? h("div", { class: "cut small soft" }, account) : null),
      h("span", { class: "number" }, short(sum(tokens))), h("span", { class: "turn" }, "❯"));
  }
  return h("div", { class: "account stack" }, head,
    h("div", { class: "bar" }, h("i", { style: { width: `${100 * sum(tokens) / largest}%`, background: color(account) } })),
    account === UNKNOWN ? null : h("div", { class: "inside stack" }, linked.map((a) => [linked.length > 1 ? h("div", { class: "small soft cut" }, [a.organization, a.limits?.plan].filter(Boolean).join(" · ")) : null, limits(a)]),
      linked.length ? null : h("button", { class: "link small", disabled: !!view.waiting, onclick: () => signIn("claude", account.includes("@") ? account : null) }, "Sign in for live limits…")),
    isOpen ? h("div", { class: "inside stack" }, line("Output", tokens.output), line("Input", tokens.input), line("Cache writes", tokens.cacheWrite), line("Cache reads", tokens.cacheRead),
      Object.keys(models).length ? h("hr") : null, Object.entries(models).sort((a, b) => sum(b[1]) - sum(a[1])).map(([id, t]) => line(model(id), sum(t))),
      account === UNKNOWN ? h("div", { class: "small faint" }, "Sessions whose records do not name an account.") : h("button", { class: "link small", onclick: () => { Object.assign(view, { renaming: account, adding: null, draft: settings().names[account] ?? "" }); render(); } }, "Rename…")) : null);
}

function chart(shown) {
  const count = settings().chartDays, today = date(state.today);
  const days = Array.from({ length: count }, (_, i) => iso(new Date(today.getFullYear(), today.getMonth(), today.getDate() - count + 1 + i, 12)));
  const byDay = new Map(days.map((d) => [d, []]));
  for (const item of state.summary.days) if (shown.includes(item.account)) byDay.get(item.day)?.push(item);
  const total = (list) => list.reduce((a, item) => a + sum(item.tokens), 0);
  const largest = Math.max(...days.map((d) => total(byDay.get(d))), 1);
  const power = 10 ** Math.floor(Math.log10(largest)), top = [1, 2, 5, 10].map((m) => m * power).find((v) => v >= largest);
  const width = 344, right = 36, plot = width - right, height = 84, step = plot / count, gap = count > 45 ? 1 : Math.min(step * 0.28, 8), every = Math.ceil(count / 5);
  const bars = h("g"), popup = h("div", { class: "popup", hidden: true });
  const svg = h("svg", { viewBox: `0 0 ${width} 108`, role: "img", "aria-label": `Tokens per day, last ${count} days` });
  for (const part of [0, 0.5, 1]) {
    const y = height * (1 - part) + 6;
    svg.append(h("line", { x1: 0, x2: plot, y1: y, y2: y }), h("text", { x: width, y: y + 3, "text-anchor": "end" }, short(top * part)));
  }
  days.forEach((day, index) => {
    const column = h("g", { "data-day": day });
    let y = height + 6;
    for (const item of [...byDay.get(day)].sort((a, b) => shown.indexOf(a.account) - shown.indexOf(b.account))) {
      const size = height * sum(item.tokens) / top;
      y -= size;
      column.append(h("rect", { x: index * step + gap / 2, y, width: Math.max(step - gap, 0.8), height: size, fill: color(item.account) }));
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
    const list = [...byDay.get(day)].sort((a, b) => sum(b.tokens) - sum(a.tokens)), all = list.reduce((a, item) => add(a, item.tokens), ZERO);
    popup.replaceChildren(h("div", { class: "row" }, h("b", { class: "grow" }, dayTitle(day, { weekday: "short", day: "numeric", month: "short" })), h("b", { class: "number" }, short(sum(all)))),
      ...(list.length ? [h("div", { class: "soft" }, `New ${short(fresh(all))} · From cache ${short(all.cacheRead)}`), h("hr"),
        ...list.map((item) => h("div", { class: "row" }, h("span", { class: "dot", style: { background: color(item.account) } }), h("span", { class: "grow cut" }, title(item.account)), h("span", { class: "number" }, short(sum(item.tokens)))))]
        : [h("div", { class: "soft" }, "No use")]));
    popup.style.left = `${clamp((days.indexOf(day) + 0.5) * step - 122, 0, width - 244)}px`;
  };
  const wrap = h("div", { class: "chart",
    onpointermove: (e) => { const box = svg.getBoundingClientRect(), x = (e.clientX - box.left) * width / box.width; point(x >= 0 && x < plot && e.clientY >= box.top ? days[Math.floor(x / step)] : null); },
    onpointerleave: () => point(null) }, svg, popup);
  if (view.day && byDay.has(view.day)) queueMicrotask(() => point(view.day));
  return h("section", { class: "stack" }, h("div", { class: "head-line small soft" },
    h("select", { "aria-label": "Chart range", onpointerdown: () => { view.picking = Date.now(); }, onblur: () => { view.picking = 0; }, onchange: (e) => { view.picking = 0; change({ chartDays: Number(e.target.value) }); } }, RANGES.map((r) => h("option", { value: r, selected: r === count }, `Last ${r} days`))),
    h("span", { class: "number", title: "Total of the days in the chart" }, short(days.reduce((a, d) => a + total(byDay.get(d)), 0)))), wrap);
}

function addAccount() {
  const pick = (kind) => { Object.assign(view, { notice: null, choosing: false }); if (isKey(kind)) { Object.assign(view, { adding: kind, renaming: null, draft: "" }); render(); } else signIn(kind); };
  const rows = [h("div", { class: "head-line" }, h("h2", {}, "Other providers"),
    h("button", { class: "button small", "aria-expanded": String(view.choosing), disabled: !!view.waiting || view.busy, onclick: () => { view.choosing = !view.choosing; view.adding = null; render(); } }, "Add account"))];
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

function usagePage() {
  const period = settings().period, accounts = allAccounts().filter((a) => !isHidden(a)), used = usage(period);
  const tokens = (a) => used[a]?.tokens ?? ZERO, total = accounts.reduce((a, name) => add(a, tokens(name)), ZERO);
  let rows = accounts.filter((a) => a !== UNKNOWN || used[a]);
  if (settings().sortsByUse) rows = [...rows].sort((a, b) => sum(tokens(b)) - sum(tokens(a)));
  const largest = Math.max(...rows.map((a) => sum(tokens(a))), 1);
  return [
    updateCard(),
    settings().knowsTray ? null : h("div", { class: "card row" }, h("span", { class: "grow" }, "Gaugewell stays in the tray, next to the clock. If you don't see its icon, look behind the small arrow there."), h("button", { class: "button", onclick: () => change({ knowsTray: true, lastVersion: state.version }) }, "OK")),
    h("header", {}, h("div", { class: "row" }, h("div", { class: "total grow" }, short(sum(total)), h("small", {}, "tokens")), state.scanning ? h("span", { class: "spin" }) : null),
      h("div", { class: "small soft", title: "New: input, output and first writes to the cache. From cache: conversation history that is read again every turn." }, `New ${short(fresh(total))} · From cache ${short(total.cacheRead)}`)),
    h("div", { class: "segments" }, PERIODS.map(([id, name]) => h("button", { "aria-pressed": String(id === period), onclick: () => change({ period: id }) }, name))),
    rows.length ? h("section", {}, rows.map((a) => accountRow(a, tokens(a), used[a]?.models ?? {}, largest)))
      : allAccounts().length ? h("div", { class: "small soft" }, accounts.length ? "No use in this period." : "No accounts to show. Turn one on in Settings.")
      : h("div", { class: "card small stack" }, h("div", {}, "No Claude Code records on this computer yet."), h("div", { class: "soft" }, "Tokens appear once you use Claude Code or the Code tab of the Claude app here. Chats on claude.ai leave no records."),
        h("button", { class: "link", disabled: !!view.waiting, onclick: () => signIn("claude") }, "Sign in to Claude for its limits…")),
    settings().showsChart && accounts.length ? chart(accounts) : null,
    providers(),
  ];
}

/** A newer version, its download, or that it has just been installed. */
function updateCard() {
  const { version, progress, installing, problem, checking } = state.update, last = settings().lastVersion;
  const card = (text, button) => h("div", { class: "card row" }, h("span", { class: "grow" }, text), button);
  if (installing) return card("Installing the update. Gaugewell starts again by itself.", h("span", { class: "spin" }));
  if (progress !== null) return card(`Downloading Gaugewell ${version}… ${progress}%`, h("span", { class: "spin" }));
  if (version) return h("div", { class: "card stack" }, h("div", { class: "row" }, h("span", { class: "grow" }, `Gaugewell ${version} is ready to install.`), h("button", { class: "button", disabled: checking, onclick: () => invoke("install_update") }, "Update")), problem ? h("div", { class: "small warn" }, problem) : null);
  if (settings().knowsTray && last && last !== state.version) return card(`Gaugewell was updated to ${state.version}.`, h("button", { class: "button", onclick: () => change({ lastVersion: state.version }) }, "OK"));
  return null;
}

function updateSettings() {
  const { checking, version, problem, isLatest, progress, installing } = state.update;
  const text = checking ? "Looking…" : problem ?? (version ? `Gaugewell ${version} is available.` : isLatest ? "Gaugewell is up to date." : `This is version ${state.version}.`);
  return h("section", { class: "stack" }, h("h2", {}, "Updates"),
    h("label", { class: "row" }, h("input", { type: "checkbox", checked: settings().looksForUpdates, onchange: (e) => change({ looksForUpdates: e.target.checked }) }), "Look for updates once a day"),
    h("div", { class: "row small" }, h("span", { class: `grow ${problem && !checking ? "warn" : "soft"}` }, text),
      version ? h("button", { class: "button", disabled: checking || progress !== null || installing, onclick: () => { open(false); invoke("install_update"); } }, "Update") : h("button", { class: "button", disabled: checking, onclick: () => invoke("look_for_update") }, "Check for updates")));
}

function settingsPage() {
  const toggle = (name, text) => h("label", { class: "row" }, h("input", { type: "checkbox", checked: settings()[name], onchange: (e) => change({ [name]: e.target.checked }) }), text);
  const remove = async (id) => { view.removing = null; try { await invoke("remove_account", { id }); } catch (error) { view.notice = String(error); } await load(); };
  const known = allAccounts(), shownLinked = state.linked;
  return [
    h("section", { class: "stack" }, h("h2", {}, "Panel"), toggle("showsChart", "Chart of daily use"), toggle("sortsByUse", "Most used account first"),
      h("label", { class: "row" }, h("input", { type: "checkbox", checked: state.autostart, onchange: async (e) => { try { await invoke("autostart", { on: e.target.checked }); } catch (error) { view.notice = String(error); } await load(); } }), "Start when I sign in to this computer")),
    known.length ? h("section", { class: "stack" }, h("h2", {}, "Shown in the total"), known.map((a) => h("label", { class: "row" },
      h("input", { type: "checkbox", checked: !isHidden(a), onchange: (e) => change({ hidden: e.target.checked ? settings().hidden.filter((n) => n !== a) : [...settings().hidden, a] }) }), h("span", { class: "cut" }, title(a))))) : null,
    h("section", { class: "stack" }, h("h2", {}, "Sign-ins and keys"), shownLinked.length ? null : h("div", { class: "small faint" }, "None yet"),
      shownLinked.map((a) => h("div", { class: "stack" }, h("div", { class: "row" }, h("span", { class: "grow" }, h("div", { class: "cut" }, a.name), h("div", { class: "small soft" }, a.existing ? `${a.title} · signed in outside Gaugewell` : a.usesKey ? "API key" : `${a.title} · signed in here`)),
        h("button", { class: "button", disabled: !!view.waiting, onclick: () => { view.removing = a.id; render(); } }, "Remove")),
        view.removing === a.id ? h("div", { class: "card small stack" }, h("div", {}, a.existing ? "Take it off the list? You stay signed in to the tool itself." : a.usesKey ? "Delete this API key from this computer?" : "Sign this account out of Gaugewell? Its token history stays."),
          h("div", { class: "row" }, h("button", { class: "button", onclick: () => remove(a.id) }, "Remove"), h("button", { class: "button", onclick: () => { view.removing = null; render(); } }, "Cancel"))) : null)),
      h("button", { class: "link small", onclick: async () => { await invoke("find_existing"); say("Looking for Claude Code and Codex sign-ins on this computer…"); } }, "Look for existing sign-ins again")),
    updateSettings(),
    h("section", { class: "row small faint" }, h("span", { class: "grow" }, `Gaugewell ${state.version} · not affiliated with Anthropic or OpenAI`), h("button", { class: "button", onclick: () => invoke("quit") }, "Quit")),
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
  Object.assign(view, { settings: settingsPage, notice: null, renaming: null, adding: null, removing: null, choosing: false, draft: "", day: null });
  content.scrollTop = 0;
  render();
}

let fitted = 0;
/** The window is as tall as its content, as far as the screen allows. */
function fit() {
  const style = getComputedStyle(content), last = [...content.children].at(-1);
  const inner = last ? last.getBoundingClientRect().bottom - content.getBoundingClientRect().top + content.scrollTop : 0;
  const height = Math.ceil(inner + parseFloat(style.paddingBottom) + footer.offsetHeight);
  if (height !== fitted) { fitted = height; invoke("fit", { height }); }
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
