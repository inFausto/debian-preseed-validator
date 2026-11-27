"use strict";
// Preseed Validator UI: the profile lives in P, every input is bound to a dotted path
// (data-bind="system.hostname"); the server validates, previews and builds.

const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
const DRAFT = "preseed-validator.draft.v1";
let META, P, V = { errors: [], warnings: [] }, step = 0;
let strict = false;
try { strict = localStorage.getItem("preseed-validator.strict") === "1"; } catch (e) { /* private mode */ }
let previewFiles = [], fileSel = null, fileView = "diff", job = null, logOffset = 0, pollTimer = null;

// ---------------------------------------------------------------- utils
function get(path, o = P) { return path.split(".").reduce((a, k) => (a == null ? a : a[k]), o); }
function set(path, v, o = P) {
  const ks = path.split("."); const last = ks.pop();
  const t = ks.reduce((a, k) => (a[k] ??= {}), o); t[last] = v;
}
function el(tag, attrs = {}, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v == null || v === false) continue;
    if (k === "class") e.className = v; else if (k === "text") e.textContent = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v); else e.setAttribute(k, v === true ? "" : v);
  }
  for (const c of kids.flat()) if (c != null) e.append(c.nodeType ? c : document.createTextNode(c));
  return e;
}
async function api(path, body) {
  const r = await fetch(path, body === undefined ? {} :
    { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  const d = await r.json().catch(() => ({ error: `HTTP ${r.status}` }));
  if (!r.ok) throw new Error(d.error || `HTTP ${r.status}`);
  return d;
}
function debounce(fn, ms) { let t; return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); }; }
function randomPw(n = 16) {
  const abc = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
  const b = crypto.getRandomValues(new Uint32Array(n));
  return [...b].map(x => abc[x % abc.length]).join("");
}
function deepMerge(base, over) {
  if (Array.isArray(base) || typeof base !== "object" || base === null) return over === undefined ? base : over;
  const out = { ...base };
  for (const [k, v] of Object.entries(over || {}))
    out[k] = (k in base && typeof base[k] === "object" && !Array.isArray(base[k]) && v && typeof v === "object")
      ? deepMerge(base[k], v) : v;
  return out;
}
const fresh = () => structuredClone(META.default_profile);

// ---------------------------------------------------------------- draft
function saveDraft() {
  const d = structuredClone(P);
  d.accounts.root_password = ""; d.accounts.password = ""; d.install.passphrase = "";   // secrets never in the browser storage
  try { localStorage.setItem(DRAFT, JSON.stringify(d)); } catch (e) { /* private mode */ }
}
function loadDraft() {
  try { const d = JSON.parse(localStorage.getItem(DRAFT) || "null"); return d && deepMerge(fresh(), d); }
  catch (e) { return null; }
}

// ---------------------------------------------------------------- binding
function readInput(inp) {
  if (inp.type === "checkbox") return inp.checked;
  if (inp.type === "number") return inp.value === "" ? "" : Number(inp.value);
  if (inp.hasAttribute("data-list")) return inp.value.split(/\s+/).filter(Boolean);
  return inp.value;
}
function writeInput(inp) {
  const v = get(inp.dataset.bind);
  if (inp.type === "checkbox") inp.checked = !!v;
  else if (inp.type === "radio") inp.checked = inp.value === v;
  else if (inp.hasAttribute("data-list")) { if (document.activeElement !== inp) inp.value = (v || []).join(" "); }
  else if (document.activeElement !== inp || inp.tagName === "SELECT") inp.value = v ?? "";
}
function syncInputs(root = document) { $$("[data-bind]", root).forEach(writeInput); }

document.addEventListener("input", onBound);
document.addEventListener("change", onBound);
function onBound(ev) {
  const inp = ev.target;
  if (!inp.dataset || !inp.dataset.bind) return;
  if (inp.type === "radio" && !inp.checked) return;
  if (ev.type === "input" && (inp.type === "checkbox" || inp.type === "radio" || inp.tagName === "SELECT")) return;
  const path = inp.dataset.bind;
  set(path, readInput(inp));
  if (path === "system.locale") {                       // the language drives the regional defaults
    const l = META.locales[P.system.locale];
    if (l) { P.system.keyboard = l.keyboard; P.system.timezone = l.timezone; }
    syncInputs();
  }
  if (path === "install.encrypt" && !P.install.encrypt) { P.install.tpm_unlock = false; syncInputs(); }   // its checkbox hides
  changed();
}
function changed() {
  saveDraft(); refreshConditionals(); validateSoon();
  if (step === 3) previewSoon();
}
function refreshConditionals() {
  $$("[data-if]").forEach(e => {
    const [path, val] = e.dataset.if.split("=");
    const v = get(path);
    e.hidden = val === undefined ? !v : String(v) !== val;
  });
}
// ---------------------------------------------------------------- static selects
function fillSelects() {
  $("#locale").replaceChildren(...Object.entries(META.locales).map(([k, l]) => el("option", { value: k, text: `${l.label} (${k})` })));
  $("#keyboard").replaceChildren(...Object.entries(META.keyboards).map(([k, l]) => el("option", { value: k, text: `${l} (${k})` })));
  $("#tzlist").replaceChildren(...META.timezones.map(t => el("option", { value: t })));
  $("#partitioning").replaceChildren(...Object.entries(META.partitioning).map(([k, l]) =>
    el("label", {}, el("input", { type: "radio", name: "part", "data-bind": "install.partitioning", value: k }), ` ${l}`)));
  $("#version").textContent = `v${META.version}`;
}

// ---------------------------------------------------------------- validation
const STEP_OF = f => /^(profile_name|system)/.test(f) ? 0 : /^accounts/.test(f) ? 1
  : /^(services|packages|install)/.test(f) ? 2 : 3;
const validateSoon = debounce(async () => {
  try { V = await api("/api/validate", { profile: P, strict }); } catch (e) { V = { errors: [{ field: "", msg: e.message }], warnings: [] }; }
  markErrors(); if (step === 3) renderSummary();
}, 250);

function markErrors() {
  $$(".invalid").forEach(e => e.classList.remove("invalid"));
  $$(".err-msg").forEach(e => e.remove());
  const counts = [0, 0, 0, 0];
  for (const e of V.errors) {
    counts[STEP_OF(e.field)]++;
    const target = $(`[data-bind="${CSS.escape(e.field)}"]`);
    if (!target) continue;
    const field = target.closest(".field, .check") || target;
    field.classList.add("invalid");
    if (!$(".err-msg", field)) field.append(el("small", { class: "err-msg", text: e.msg }));
  }
  $$("#steps button").forEach((b, i) => {
    const badge = $(".badge", b); badge.hidden = !counts[i]; badge.textContent = counts[i];
  });
  const st = $("#vstatus");
  st.textContent = V.errors.length ? `${V.errors.length} to fix` : (V.warnings.length ? `ready · ${V.warnings.length} warnings` : "ready");
  st.className = "status" + (V.errors.length ? " bad" : "");
}

// ---------------------------------------------------------------- steps
function go(n) {
  step = Math.max(0, Math.min(3, n));
  $$("section.step").forEach(s => s.hidden = Number(s.dataset.step) !== step);
  $$("#steps button").forEach(b => b.classList.toggle("on", Number(b.dataset.step) === step));
  $("#prev").style.visibility = step ? "visible" : "hidden";
  $("#next").style.visibility = step < 3 ? "visible" : "hidden";
  if (step === 3) { renderSummary(); previewSoon(); loadJobs(); }
  window.scrollTo({ top: 0 });
  try { localStorage.setItem("preseed-validator.step", step); } catch (e) { /* ignore */ }
}

// ---------------------------------------------------------------- summary
function renderSummary() {
  const l = META.locales[P.system.locale] || {};
  const items = [
    ["Language", `${l.label || P.system.locale} · keyboard ${P.system.keyboard}`],
    ["Time zone", P.system.timezone],
    ["Hostname", `${P.system.hostname}.${P.system.domain}`],
    ["User", P.accounts.user ? `${P.accounts.user}${P.accounts.lock_root ? " (sudo)" : ""}` : "none"],
    ["Root", P.accounts.lock_root ? "no password" : P.accounts.root_password ? "password set" : "password not set"],
    ["Services", [P.services.ssh && (P.services.ssh_password_auth ? "SSH" : "SSH (keys only)"),
      P.services.auto_updates && "automatic updates", P.services.ansible && "Ansible-ready"].filter(Boolean).join(", ") || "none"],
    ["Install", `${META.partitioning[P.install.partitioning] || P.install.partitioning}${P.install.encrypt ? (P.install.tpm_unlock ? " (encrypted, TPM unlock)" : " (encrypted)") : P.install.lvm ? " (LVM)" : ""} · then ${P.install.after_install}`],
    ["Install-tested", coverageText()],
  ];
  $("#summary").replaceChildren(...items.map(([k, v]) => el("div", { class: "card" }, el("b", { text: k }), el("span", { text: v }))));

  const box = $("#problems"); box.replaceChildren();
  if (V.errors.length) box.append(el("div", { class: "note err" }, el("b", { text: "To fix before building" }),
    el("ul", {}, V.errors.map(e => el("li", {}, el("a", { href: "#", onclick: ev => { ev.preventDefault(); go(STEP_OF(e.field)); } }, e.msg))))));
  if (V.warnings.length) box.append(el("div", { class: "note warn" }, el("b", { text: "Warnings" }),
    el("ul", {}, V.warnings.map(w => el("li", { text: w.msg })))));
  $("#stage").disabled = V.errors.length > 0;
  const e = META.engine;
  $("#engine").textContent = e.engine === "local" ? (e.can_build ? "Build inside the Preseed Validator container: ~6-10 min, downloads ~1 GB."
      : "The container is not privileged: restart it with --privileged (see below) to build the ISO.")
    : e.can_build ? `Build from the browser with ${e.engine}${e.root ? " (root)" : " (sudo)"}: ~6-10 min, downloads ~1 GB.`
    : `Build from the browser not available (${!e.engine ? "docker/podman missing" : "needs root or passwordless sudo"}): you will get the command.`;
}

function coverageText() {
  const c = V.coverage || META.coverage;
  if (!c || !c.date) return "no install test results";
  const hw = c.hardware ? Object.values(c.hardware).flat().join(", ") : "";
  return `${c.tested ? "yes, every option" : "not every option (see warnings)"} · ${c.passed}/${c.cases} installs passed on ${c.date}` + (hw ? ` · ${hw}` : "");
}

// ---------------------------------------------------------------- preview
const previewSoon = debounce(async () => {
  try { previewFiles = (await api("/api/preview", { profile: P })).files; }
  catch (e) { previewFiles = []; $("#file-content").textContent = "Preview not available: " + e.message; }
  const order = { changed: 0, new: 1, same: 2 };
  previewFiles.sort((a, b) => order[a.status] - order[b.status] || a.path.localeCompare(b.path));
  if (!previewFiles.find(f => f.path === fileSel)) fileSel = (previewFiles.find(f => f.status !== "same") || previewFiles[0] || {}).path;
  renderFiles();
}, 300);
const STATUS_LABEL = { changed: "changed", new: "new", same: "unchanged" };
function renderFiles() {
  $("#file-list").replaceChildren(...previewFiles.map(f => el("li", { class: f.path === fileSel ? "on" : "",
    onclick: () => { fileSel = f.path; renderFiles(); } }, el("span", { text: f.path }), el("em", { class: f.status, text: STATUS_LABEL[f.status] }))));
  const f = previewFiles.find(x => x.path === fileSel);
  const pre = $("#file-content"); pre.replaceChildren();
  if (!f) return;
  if (fileView === "content") { pre.textContent = f.content; return; }
  if (!f.diff) { pre.textContent = "No difference from the repo."; return; }
  for (const line of f.diff.split("\n")) {
    const cls = line.startsWith("@@") ? "d-hunk" : line.startsWith("+") ? "d-add" : line.startsWith("-") ? "d-del" : null;
    pre.append(cls ? el("span", { class: cls, text: line }) : line, "\n");
  }
}
$$(".file-tabs button").forEach(b => b.addEventListener("click", () => {
  fileView = b.dataset.view; $$(".file-tabs button").forEach(x => x.classList.toggle("on", x === b)); renderFiles();
}));

// ---------------------------------------------------------------- jobs
async function stage() {
  const btn = $("#stage"); btn.disabled = true; btn.textContent = "Preparing…";
  try { job = await api("/api/stage", { profile: P, strict }); renderJob(); loadJobs(); }
  catch (e) { $("#job").replaceChildren(el("div", { class: "note err", text: e.message })); }
  finally { btn.disabled = V.errors.length > 0; btn.textContent = "Prepare the tree"; }
}
function copyBox(text) {
  return el("div", { class: "cmd" }, el("pre", { text }),
    el("button", { class: "btn small", type: "button", onclick: ev => { navigator.clipboard.writeText(text); ev.target.textContent = "Copied"; } }, "Copy"));
}
const STATE_LABEL = { staged: "tree ready", "check-failed": "check failed", building: "building", done: "ISO ready",
  failed: "build failed", cancelled: "cancelled", interrupted: "interrupted", staging: "preparing" };
function renderJob() {
  const box = $("#job"); box.replaceChildren();
  if (!job) return;
  const base = `/api/jobs/${job.id}`;
  const e = META.engine;
  const canBuild = e.can_build && ["staged", "failed", "cancelled", "interrupted"].includes(job.status) && !job.isos.length;
  box.append(el("div", { class: "job card" },
    el("div", { class: "row" }, el("b", { text: `Job ${job.id}` }), el("span", { class: `pill ${job.status}`, text: STATE_LABEL[job.status] || job.status })),
    job.check && el("details", { open: !job.check.ok }, el("summary", { text: job.check.ok ? "tools/check.sh: ok" : "tools/check.sh: FAILED" }), el("pre", { text: job.check.output })),
    el("div", { class: "row" },
      el("a", { class: "btn", href: `${base}/tree.tar.gz` }, "Download tree (.tar.gz)"),
      canBuild && el("button", { class: "btn primary", type: "button", onclick: build }, "Start ISO build"),
      job.status === "building" && el("button", { class: "btn danger", type: "button", onclick: cancel }, "Cancel build"),
      job.isos.map(i => el("a", { class: "btn primary", href: `${base}/iso/${encodeURIComponent(i)}` }, `Download ${i}`))),
    e.engine === "local" && !e.can_build && el("div", {},
      el("p", { class: "hint", text: "The container runs without --privileged: live-build cannot mount /proc. Restart it like this (jobs stay in the volume):" }),
      copyBox("docker compose up -d   # compose.yaml already has privileged: true\n# or\ndocker run -d --name preseed-validator --privileged -p 127.0.0.1:8765:8765 -v preseed-validator-data:/data preseed-validator")),
    !e.can_build && e.engine !== "local" && el("div", {},
      el("p", { class: "hint", text: "Run on your computer (needs sudo); the ISO lands in the job's iso/ folder:" }),
      copyBox(job.command)),
    ["building", "done", "failed", "cancelled", "interrupted"].includes(job.status) && el("pre", { class: "log", id: "log" })));
  if (["building", "done", "failed", "cancelled", "interrupted"].includes(job.status)) { logOffset = 0; pollLog(); }
}
async function pollLog() {
  clearTimeout(pollTimer);
  if (!job) return;
  try {
    const r = await api(`/api/jobs/${job.id}/log?offset=${logOffset}`);
    const pre = $("#log");
    if (pre && r.text) { const atEnd = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 30; pre.append(r.text); if (atEnd) pre.scrollTop = pre.scrollHeight; }
    logOffset = r.offset;
    if (r.status !== job.status) { job = await api(`/api/jobs/${job.id}`); renderJob(); loadJobs(); return; }
    if (r.status === "building") pollTimer = setTimeout(pollLog, 1500);
  } catch (e) { pollTimer = setTimeout(pollLog, 4000); }
}
async function build() {
  try { job = await api(`/api/jobs/${job.id}/build`, {}); renderJob(); loadJobs(); }
  catch (e) { alert(e.message); }
}
async function cancel() {
  if (!confirm("Cancel the running build?")) return;
  try { await api(`/api/jobs/${job.id}/cancel`, {}); } catch (e) { alert(e.message); }
}
async function loadJobs() {
  let jobs = [];
  try { jobs = (await api("/api/jobs")).jobs; } catch (e) { return; }
  const box = $("#jobs");
  if (!jobs.length) { box.replaceChildren(el("p", { class: "hint", text: "No builds yet." })); return; }
  box.replaceChildren(...jobs.map(j => el("div", { class: "jrow" },
    el("span", { class: `pill ${j.status}`, text: STATE_LABEL[j.status] || j.status }),
    el("b", { text: j.profile_name }), el("span", { class: "mono", text: j.created }),
    el("a", { href: "#", onclick: ev => { ev.preventDefault(); job = j; renderJob(); $("#job").scrollIntoView({ behavior: "smooth" }); } }, "open"),
    j.isos.map(i => el("a", { href: `/api/jobs/${j.id}/iso/${encodeURIComponent(i)}` }, i)),
    j.status !== "building" && el("a", { href: "#", class: "danger", onclick: async ev => {
      ev.preventDefault(); if (!confirm(`Delete job ${j.id} and its files?`)) return;
      try { await api(`/api/jobs/${j.id}/delete`, {}); if (job && job.id === j.id) { job = null; renderJob(); } loadJobs(); } catch (e) { alert(e.message); }
    } }, "delete"))));
}

// ---------------------------------------------------------------- import / export
function exportProfile() {
  const withPw = confirm("Include the passwords in the file?\n\nOK = yes (keep it safe) · Cancel = no");
  const d = structuredClone(P);
  if (!withPw) { d.accounts.root_password = ""; d.accounts.password = ""; d.install.passphrase = ""; }
  const a = el("a", { href: URL.createObjectURL(new Blob([JSON.stringify(d, null, 2)], { type: "application/json" })),
    download: `preseed-validator-${P.profile_name || "profile"}.json` });
  a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}
$("#import").addEventListener("change", async ev => {
  const f = ev.target.files[0]; if (!f) return;
  try { P = deepMerge(fresh(), JSON.parse(await f.text())); rerender(); }
  catch (e) { alert("Invalid profile: " + e.message); }
  ev.target.value = "";
});
$("#export").addEventListener("click", exportProfile);
$("#reset").addEventListener("click", () => { if (confirm("Go back to the default profile?")) { P = fresh(); rerender(); } });

// ---------------------------------------------------------------- misc wiring
document.addEventListener("click", ev => {
  const gen = ev.target.closest("[data-gen]");
  if (gen) { set(gen.dataset.gen, randomPw(16)); syncInputs(); changed();
    const inp = $(`[data-bind="${gen.dataset.gen}"]`); if (inp && inp.type === "password") inp.type = "text"; }
  const tg = ev.target.closest("[data-toggle-pw]");
  if (tg) { const inp = $("input", tg.parentElement); inp.type = inp.type === "password" ? "text" : "password"; tg.textContent = inp.type === "password" ? "Show" : "Hide"; }
});
$$("#steps button").forEach(b => b.addEventListener("click", () => go(Number(b.dataset.step))));
$("#prev").addEventListener("click", () => go(step - 1));
$("#next").addEventListener("click", () => go(step + 1));
$("#stage").addEventListener("click", stage);
$("#strict").checked = strict;
$("#strict").addEventListener("change", ev => {
  strict = ev.target.checked;
  try { localStorage.setItem("preseed-validator.strict", strict ? "1" : "0"); } catch (e) { /* ignore */ }
  validateSoon();
});

function rerender() { syncInputs(); changed(); if (step === 3) renderSummary(); }

(async function init() {
  try { META = await api("/api/meta"); }
  catch (e) { document.body.replaceChildren(el("p", { class: "note err", text: "Preseed Validator server not reachable: " + e.message })); return; }
  P = loadDraft() || fresh();
  fillSelects(); rerender();
  let s = 0; try { s = Number(localStorage.getItem("preseed-validator.step") || 0); } catch (e) { /* ignore */ }
  const h = location.hash.match(/step=(\d)/);
  go(h ? Number(h[1]) - 1 : s);
})();
