const $ = (selector) => document.querySelector(selector);
const fragmentToken = window.location.hash.slice(1);
if (/^[A-Za-z0-9_-]{43,128}$/.test(fragmentToken)) {
  sessionStorage.setItem("tokenfleet-action-token", fragmentToken);
  history.replaceState(null, "", window.location.pathname);
}
const actionToken = sessionStorage.getItem("tokenfleet-action-token") || "";
const actionHeaders = {"X-TokenFleet-Action": "1", "X-TokenFleet-Token": actionToken};
const formatTokens = (value) => new Intl.NumberFormat("zh-CN", {notation: value >= 1000000 ? "compact" : "standard", maximumFractionDigits: 1}).format(value || 0);

function bars(target, values) {
  const entries = Object.entries(values || {}).sort(([a, x], [b, y]) => y - x || a.localeCompare(b));
  if (!entries.length) { target.innerHTML = '<p class="empty">暂无本周记录</p>'; return; }
  const max = entries.reduce((largest, [, value]) => Math.max(largest, value), 1);
  target.innerHTML = entries.map(([name, value]) => `<div class="bar"><div><span title="${escapeHTML(name)}">${escapeHTML(name)}</span><b>${formatTokens(value)}</b></div><progress value="${Number(value)}" max="${max}" aria-label="${escapeHTML(name)}"></progress></div>`).join("");
}

function escapeHTML(value) {
  return String(value).replace(/[&<>"']/g, (char) => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[char]));
}

let generation = 0;
function showRank(data) {
  if (data.rank?.rank) {
    $("#rank").textContent = `#${data.rank.rank}`;
    $("#rank-detail").textContent = `账号合计 ${formatTokens(Number(data.rank.metric_value || 0))} Token · 共 ${data.rank.total_entries} 人`;
  } else {
    $("#rank").textContent = "—";
    $("#rank-detail").textContent = data.rank_error || "尚未进入公开名次";
  }
}

async function loadRank(current) {
  try {
    const response = await fetch("/api/rank", {cache: "no-store"});
    if (!response.ok) throw new Error();
    const result = await response.json();
    if (current === generation) showRank(result);
  } catch {
    if (current === generation) showRank({rank_error: "暂时无法读取社群名次"});
  }
}

async function fetchLocal() {
  let response = await fetch("/api/local", {cache: "no-store"});
  // The previous dashboard process can briefly serve newer static files during an upgrade.
  const combined = response.status === 404;
  if (combined) response = await fetch("/api/data", {cache: "no-store"});
  if (!response.ok) throw new Error("本机统计暂时不可用");
  return {data: await response.json(), combined};
}

async function load() {
  clearPersonal();
  const current = ++generation;
  $("#status").textContent = "正在刷新本机用量…";
  let result;
  try {
    result = await fetchLocal();
  } catch {
    if (current !== generation) return;
    showRank({rank_error: "本机统计暂时不可用，请刷新重试"});
    throw new Error("本机统计暂时不可用");
  }
  if (current !== generation) return;
  const {data, combined} = result;
  $("#today-total").textContent = formatTokens(data.today.total_tokens);
  $("#week-total").textContent = formatTokens(data.week.total_tokens);
  $("#history-total").textContent = data.history ? formatTokens(data.history.total_tokens) : "—";
  $("#history-days").textContent = data.history ? `有记录 ${data.history.active_days} 天` : "升级完成后重新打开查看";
  if (combined || data.rank_error) {
    showRank(data);
  } else {
    showRank({rank_error: "正在读取名次…"});
    void loadRank(current);
  }
  const mode = {paused: "自动同步已暂停，升级不会重新开启", task: "计划任务 · 每 6 小时同步", login: "登录启动 · 每 6 小时同步，失败自动重试", manual: "未启用自动同步，可手动运行 tokenfleet sync"};
  $("#sync-error").textContent = [mode[data.sync?.mode] || "自动同步状态待确认", data.sync?.last_error].filter(Boolean).join(" · ");
  const skipped = Object.values(data.sync?.skipped_records || {}).reduce((sum, value) => sum + value, 0);
  $("#sync-skipped").textContent = [skipped ? `本轮跳过 ${skipped} 条无法确认完整用量的记录，正常记录仍计入` : "", data.sync?.omitted_buckets ? `上次同步有 ${data.sync.omitted_buckets} 项用量只保留在本机（模型名是文件路径或服务器拒收）` : ""].filter(Boolean).join("；");
  showHealth(data.sync || {});
  if (data.sync?.connected && !checkedAutomatically) {
    checkedAutomatically = true;
    void checkVersion();
  }
  bars($("#tools"), data.week.tools);
  bars($("#models"), data.week.models);
  $("#experimental").checked = data.experimental.enabled;
  $("#sources").innerHTML = Object.entries(data.experimental.scan_paths).map(([name, paths]) => `<details><summary><b>${escapeHTML(name)}</b><span>${escapeHTML(data.experimental.sources[name] || "disabled")}</span></summary>${paths.map((path) => `<code>${escapeHTML(path)}</code>`).join("")}</details>`).join("");
  $("#cursor-state").textContent = data.cursor.imported ? `已导入 · 当前窗口 ${data.cursor.records} 条` : "未导入";
  $("#cursor-delete").disabled = !data.cursor.imported;
  $("#status").textContent = data.privacy;
}

$("#annual").addEventListener("click", () => run(async () => {
  const response = await fetch("/api/annual", {method:"POST", headers:{...actionHeaders, "Content-Type":"application/json"}, body:"{}"});
  if (!response.ok) throw new Error((await response.json()).error || "年度报告暂时不可用");
}));

let deviceCodeExpiry = 0;
let deviceCodeTimer;
function clearDeviceCode() {
  $("#device-code").value = "";
  $("#device-code-expiry").textContent = "";
  $("#copy-device-code").disabled = true;
  deviceCodeExpiry = 0;
  clearTimeout(deviceCodeTimer);
}
async function addDevice() {
  clearDeviceCode();
  $("#add-device").disabled = true;
  try {
    const response = await fetch("/api/devices/add-code", {method: "POST", headers: {...actionHeaders, "Content-Type": "application/json"}, body: "{}", cache: "no-store"});
    const code = await response.json();
    if (!response.ok) throw new Error(code.error || "无法生成设备码");
    deviceCodeExpiry = Date.parse(code.expires_at);
    if (!/^[A-Za-z0-9_-]{32,256}$/.test(code.enrollment_token) || !Number.isFinite(deviceCodeExpiry) || deviceCodeExpiry <= Date.now()) throw new Error("设备码无效或已过期");
    $("#device-code").value = code.enrollment_token;
    $("#copy-device-code").disabled = false;
    $("#device-code-expiry").textContent = `有效至 ${new Date(deviceCodeExpiry).toLocaleTimeString("zh-CN")}，只用一次`;
    deviceCodeTimer = setTimeout(clearDeviceCode, deviceCodeExpiry - Date.now());
  } finally { $("#add-device").disabled = false; }
}
async function copyDeviceCode() {
  if (deviceCodeExpiry <= Date.now()) { clearDeviceCode(); throw new Error("设备码已过期，请重新生成"); }
  await navigator.clipboard.writeText($("#device-code").value);
}
window.addEventListener("pagehide", clearDeviceCode);
$("#add-device").addEventListener("click", () => run(addDevice));
$("#copy-device-code").addEventListener("click", () => run(copyDeviceCode));

async function setExperimental(enabled) {
  const response = await fetch("/api/settings/experimental", {method: "POST", headers: {...actionHeaders, "Content-Type": "application/json"}, body: JSON.stringify({enabled})});
  if (!response.ok) throw new Error((await response.json()).error || "开关保存失败");
  await load();
}

async function importCursor() {
  const file = $("#cursor-file").files[0];
  if (!file) throw new Error("请先选择 Cursor Usage CSV");
  const response = await fetch("/api/cursor/import", {method: "POST", headers: {...actionHeaders, "Content-Type": "text/csv"}, body: file});
  const value = await response.json();
  if (!response.ok) throw new Error(value.error || "Cursor CSV 导入失败");
  $("#cursor-file").value = "";
  await load();
  $("#status").textContent = `Cursor CSV：新增 ${value.added_records} 条，归档共 ${value.total_records} 条。`;
}

async function deleteCursor() {
  const response = await fetch("/api/cursor/import", {method: "DELETE", headers: actionHeaders});
  const value = await response.json();
  if (!response.ok) throw new Error(value.error || "Cursor 导入删除失败");
  await load();
}

async function run(action) {
  try {
    await action();
  } catch (error) {
    if (action !== load) {
      try { await load(); } catch (_) {}
    }
    $("#status").textContent = error.message;
  }
}
$("#refresh").addEventListener("click", () => run(load));
$("#experimental").addEventListener("change", (event) => run(() => setExperimental(event.target.checked)));
$("#cursor-import").addEventListener("click", () => run(importCursor));
$("#cursor-delete").addEventListener("click", () => run(deleteCursor));


function showHealth(sync) {
  const value = sync.pending;
  $("#pending").textContent = Number.isInteger(value) ? "待上传日汇总 " + value + " 条" : "暂无可比对的同步回执";
  const labels = {missing:"未发现数据源", missing_db:"未发现数据库", missing_import:"尚未导入",
    disabled:"已关闭", unreadable:"无法读取", missing_table:"数据表待适配", ok:"已计入", incomplete_history_base:"历史不完整", unreadable_db:"无法读取",
    schema_mismatch:"格式待适配", missing_valid_rows:"暂无有效用量", discovered_no_usage:"暂无有效用量"};
  const fragment = document.createDocumentFragment();
  for (const [name,n] of Object.entries(sync.records || {})) {
    const status = sync.sources?.[name];
    const skipped = sync.skipped_records?.[name] || 0;
    if (!n && !skipped && !["Codex","Claude Code"].includes(name) &&
        ["disabled","missing_db","missing","missing_import",undefined].includes(status)) continue;
    const item = document.createElement("span");
    const text = labels[status] || status || (n ? "已计入" : "暂无记录");
    item.textContent = name + " · " + text + (n ? " " + n + " 条" : "") + (skipped ? " · 跳过 " + skipped : "");
    if (!n && !skipped && [undefined,"disabled","missing_db","missing","missing_import"].includes(status)) {
      item.className = "inactive";
    } else if (!n || skipped || (status && status !== "ok")) item.className = "attention";
    fragment.append(item);
  }
  if (sync.model_hints?.length) {
    const hint = document.createElement("span");
    hint.className = "inactive";
    hint.textContent = "未确认型号 · 仅本机提示 " + sync.model_hints.join("、");
    fragment.append(hint);
  }
  $("#health-sources").replaceChildren(fragment);
  const showTime = stamp => new Date(stamp).toLocaleString("zh-CN");
  $("#sync-success").textContent = [sync.last_attempt_at ? "最近尝试 " + showTime(sync.last_attempt_at) : "暂无尝试",
    sync.last_success_at ? "上次确认 " + showTime(sync.last_success_at) : "尚无服务器确认"].join(" · ");
}

async function privateAction(name) {
  const res = await fetch("/api/" + name, {method:"POST",cache:"no-store",
    headers:{...actionHeaders, "Content-Type":"application/json"}, body:"{}"});
  const data = await res.json();
  if (!res.ok) throw new Error(data.error || "未完成操作");
  return data;
}

function table(labels, rows) {
  const el = document.createElement("table");
  const title = el.createTHead().insertRow();
  for (const name of labels) {
    const header = document.createElement("th");
    header.textContent = name;
    title.append(header);
  }
  const body = el.createTBody();
  for (const cells of rows) {
    const row = body.insertRow();
    for (const text of cells) row.insertCell().textContent = text;
  }
  return el;
}

const personal = $("#personal-content");
const number = v => v == null ? "—" : BigInt(v).toLocaleString("zh-CN");
function renderPersonal(data) {
  const line = text => { const p = document.createElement("p"); p.textContent = text; return p; };
  const latest = row => !row.active ? "已停用" : row.last_upload ? new Date(row.last_upload).toLocaleString("zh-CN") : "暂无上传";
  const prior = BigInt(data.prior_week);
  const pct = prior > 0n ? (Number((BigInt(data.week) - prior) * 1000n / prior) / 10) + "%" : "无同期基数";
  const growth = data.fastest_model ? data.fastest_model + "  +" + number(data.gain) : "暂无增长";
  personal.replaceChildren(
    line("有记录的起始日 " + (data.first_day || "—") + " · 统计截至 " + data.through),
    table(["设备","今日","近 30 天","今年累计","上次上传"],data.devices.map(d =>
      [d.label + (d.current ? "（本机）" : ""),number(d.today),number(d.last30),number(d.year),latest(d)])),
    line("本周 " + number(data.week) + " · 上周同期 " + number(data.prior_week) + " · 变化 " + pct),
    line("本周用量增加最多的模型  " + growth),
    line("近 30 天日均 " + number(data.daily_average) + " · 活跃 " + data.active_days + " 天 · 缓存占比 " +
      (data.cache_tenths == null ? "—" : data.cache_tenths/10 + "%")),
    line("今年累计 " + number(data.year) + " · 去年全年已记录 " + number(data.prior_year)),
    table(["月份","今年","去年"],data.months.map(m => [m.month + " 月", number(m.current), number(m.previous)])));
}

let personalRequest = 0;
function clearPersonal() {
  personalRequest++;
  personal.replaceChildren();
  $("#personal").textContent = "查看本人明细";
}
window.addEventListener("pagehide",clearPersonal);
$("#personal").addEventListener("click",async () => {
  if (personal.hasChildNodes()) { clearPersonal(); return; }
  const id = ++personalRequest;
  personal.textContent = "正在读取…";
  $("#personal").textContent = "收起明细";
  try {
    const data = await privateAction("personal");
    if (id === personalRequest) renderPersonal(data);
  } catch (e) {
    if (id === personalRequest) { personal.textContent = e.message; }
  }
});
$("#check").addEventListener("click", () => run(load));
$("#sync-now").addEventListener("click", async () => {
  const button = $("#sync-now");
  button.disabled = true;
  clearPersonal();
  button.textContent = "同步中…";
  $("#sync-message").textContent = "";
  try {
    const result = await privateAction("sync");
    await load();
    const note = result.acknowledged ? "已确认 " + result.acknowledged + " 条日汇总" : "本轮没有可上传的日汇总";
    $("#sync-message").textContent = note + (result.omitted ? "，跳过 " + result.omitted + " 条" : "");
  } catch (e) {
    try { await load(); } catch (_) {}
    $("#sync-message").textContent = e.message;
  }
  finally { button.disabled = false; button.textContent = "立即同步"; }
});
let checkedAutomatically = false;
load().catch((error) => { $("#status").textContent = error.message; });

let sourceVersion;
async function checkVersion() {
  sourceVersion = null;
  $("#upgrade").hidden = true;
  $("#version-check").disabled = true;
  try {
    const v = await privateAction("version");
    if (typeof v.available !== "boolean") throw new Error("未获取到正式版本");
    sourceVersion = v;
    $("#version").textContent = "当前版本 " + v.current + (v.available ? " · 可升级到 " + v.version : " · 已是最新版本");
    $("#upgrade").hidden = !v.available;
  } catch (error) { $("#version").textContent = error.message; }
  finally { $("#version-check").disabled = false; }
}
$("#version-check").addEventListener("click",checkVersion);
$("#upgrade").addEventListener("click",async () => {
  const v = sourceVersion;
  if (!v?.available || !window.confirm("请先核对官方发布的完整提交号。\n" + v.commit + "\n确认升级到 " + v.version + "？将关闭本机页面进程并保留用量和连接。")) return;
  $("#upgrade").disabled = true;
  try {
    const res = await fetch("/api/upgrade",{method:"POST",headers:{...actionHeaders,"Content-Type":"application/json"},
      body:JSON.stringify({version:v.version,commit:v.commit})});
    const body = await res.json();
    if (!res.ok || !body.started) throw new Error(body.error || "升级未开始");
    $("#version").textContent = "升级助手已启动。请在新页面检查版本。";
  } catch (error) { $("#version").textContent = error.message; $("#upgrade").disabled = false; }
});
