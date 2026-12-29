import { formatPublicCost } from "./community-contract.js?v=beta19";
import { formatTokenCount as count } from "./server-adapter.js?v=beta19";

export const isYear = period => period === "year" || period === "last_year";

// Use only the public member response, never the 100-row all-time trend or
// the browser clock. No interpolation for days missing from the ledger.
export function yearSummary(person) {
  const { startDate: start, endDate: end } = person;
  const year = start?.slice(0, 4);
  const valid = day => /^20\d\d-\d\d-\d\d$/.test(day) &&
    Number.isFinite(Date.parse(day)) && new Date(day).toISOString().slice(0, 10) === day;
  if (!valid(start) || !valid(end) || start !== year + "-01-01" ||
      end < start || end.slice(0, 4) !== year) return null;
  const months = Array(12).fill(0n);
  const dates = new Set();
  let peak = null, active = 0, first = "", last = "";
  for (const row of person.dailyTrend) {
    const { date } = row;
    if (!valid(date) || date < start || date > end || dates.has(date)) return null;
    dates.add(date);
    const amount = BigInt(row.totalTokens);
    if (amount <= 0n) continue;
    months[Number(date.slice(5, 7)) - 1] += amount;
    active++;
    if (!first || first > date) first = date;
    if (last < date) last = date;
    if (!peak || amount > peak.amount || (amount === peak.amount && date < peak.date)) peak = { amount, date };
  }
  if (months.reduce((a, b) => a + b, 0n) !== BigInt(person.totalTokens)) return null;
  const highest = months.reduce((a, b) => a > b ? a : b);
  return { year, start, end, active, peak, first, last, months, highest,
    tool: person.tools[0]?.name || "—", model: person.models[0]?.name || "—" };
}

export function yearReport(person, period, canShare, escape) {
  const data = yearSummary(person);
  const link = "#/rank/p/" + encodeURIComponent(person.publicId);
  const nav = `<header class="community-header"><a class="community-brand" href="#/rank"><span>TF</span><strong>TokenFleet</strong></a>
    <nav><a href="${link}">个人明细</a><a href="#/rank">社群榜</a></nav></header>
    <div class="yr-heading"><h1>${data?.year || ""} 年度 AI 使用报告</h1><nav>
    ${[["last_year", "去年"], ["year", "今年"]].map(([key, name]) =>
      `<a href="${link}?period=${key}" ${period === key ? 'aria-current="page"' : ""}>${name}</a>`).join("")}</nav></div>`;
  const shell = body => `<main id="main-content" class="community-shell rank-view yr-page">${nav}${body}<div class="community-toast" aria-live="polite"></div></main>`;
  if (!data) return shell('<p class="community-empty">年度明细暂时无法核对，请刷新后重试。</p>');
  if (!data.active) return shell(`<p class="community-empty">${escape(person.displayName)} 在 ${data.year} 年还没有已同步用量。</p>`);
  const peak = data.peak;
  const lastMonth = Number(data.end.slice(5, 7));
  const facts = [
    ["输入与输出 · 不含缓存", count(person.normTokens)],
    ["活跃天数", data.active + " 天"],
    ["用量最高的一天", peak.date.slice(5) + " · " + count(peak.amount)],
    ["用量最多的工具", data.tool], ["用量最多的模型", data.model],
    ["API 标准价估算", formatPublicCost(person.cost)],
  ];
  return shell(`<article class="yr-paper"><div class="yr-head">
    <div><h2>${escape(person.displayName)}</h2><p>${data.start} 至 ${data.end} · 按已同步用量统计</p></div>
    ${canShare ? '<button class="primary-button" data-community-action="share-year">生成年度分享图</button>' : ""}
    </div><div class="yr-total"><div>累计 Token · 含缓存<strong title="${count(person.totalTokens, {compact:false})}">${count(person.totalTokens)}</strong></div>
      <div>年度社群排名<strong>${person.rank ? "#" + person.rank : "—"}</strong></div></div>
    <h3>每月用量</h3><div class="yr-chart">${data.months.map((amount, i) => {
      const label = (i + 1) + "月 · " + (i >= lastMonth ? "尚未到来" : amount ? count(amount, {compact:false}) + " Token" : "暂无记录");
      const h = Number(amount * 10000n / data.highest);
      return `<button type="button" data-month="${i}" aria-label="${label}" title="${label}" ${i >= lastMonth ? "disabled" : ""}>
        <svg viewBox="0 0 100 10000" preserveAspectRatio="none" aria-hidden="true"><rect x="0" y="${10000 - h}" width="100" height="${h}"/></svg><span>${i + 1}月</span></button>`;
    }).join("")}</div>
    <output class="yr-readout" aria-live="polite">最高月份为 ${data.months.indexOf(data.highest) + 1} 月，共 ${count(data.highest)} Token</output>
    <dl class="yr-facts">${facts.map(([k,v]) => `<div><dt>${k}</dt><dd>${escape(v)}</dd></div>`).join("")}</dl>
    <p>有记录的日期从 ${data.first} 到 ${data.last}。缺少日志或未同步的用量不计入。估算金额仅供参考，实际支出以账单为准。</p>
    ${person.mixedTimezones ? "<p>部分记录来自不同的设备时区。</p>" : ""}</article>`);
}

export async function yearPoster(person, documentRef, demo) {
  const d = yearSummary(person);
  if (!d?.active) throw new Error("年度数据尚未就绪");
  const canvas = documentRef.createElement("canvas");
  canvas.width = 1200;
  canvas.height = 1600;
  const ctx = canvas.getContext("2d");
  const ink = "#17211c", green = "#1d774f", muted = "#53645c";
  function text(value, x, y, size, color = ink, max = 1020, weight = 600) {
    ctx.fillStyle = color;
    ctx.font = weight + ' ' + size + 'px "Avenir Next", "PingFang SC", "Microsoft YaHei", sans-serif';
    ctx.fillText(value, x, y, max);
  }
  ctx.fillStyle = "#fffdf7"; ctx.fillRect(0,0,1200,1600);
  ctx.fillStyle = green; ctx.fillRect(0,0,1200,16);
  text("TokenFleet", 80, 105, 43, green);
  text(d.year + " 年度 AI 使用报告", 662, 105, 41, ink, 460);
  text(person.displayName, 80, 230, 68);
  text(d.start + " — " + d.end + "   ·   已同步用量", 80, 295, 32, muted);
  text("累计 Token（含缓存）", 80, 407, 36, muted);
  text(count(person.totalTokens), 72, 531, 110, green, 680);
  text("年度社群排名", 845, 407, 36, muted);
  text(person.rank ? "#" + person.rank : "—", 840, 530, 88, ink, 280);
  const high = d.months.indexOf(d.highest);
  text("每月用量", 80, 654, 38);
  text((high + 1) + " 月最高   " + count(d.highest) + " Token", 585, 654, 34, green, 535);
  d.months.forEach((n,i) => {
    const height = Number(n * 232n / d.highest);
    ctx.fillStyle = i === high ? green : "#98cbb1";
    ctx.fillRect(83 + i * 88, 949 - height, 60, height);
    text((i+1) + "月", 86+i*88, 995, 26, muted, 69);
  });
  const rows = [["输入与输出", count(person.normTokens)], ["活跃天数", d.active + " 天"],
    ["最高单日", d.peak.date.slice(5) + " · " + count(d.peak.amount)], ["主力工具", d.tool],
    ["主力模型", d.model], ["API 标准价估算", formatPublicCost(person.cost)]];
  rows.forEach(([label,value],i) => {
    const x = i%2 ? 610 : 80, y = 1085 + Math.floor(i/2)*134;
    text(label,x,y,30,muted); text(value,x,y+55, i===5 ? 31 : 42,ink,490);
  });
  text((demo ? "演示数据 · " : "") + "仅统计已同步用量，API 估价不等于实际支出",80,1520,30,muted);
  const blob = await new Promise((resolve,reject) => canvas.toBlob(b => b ? resolve(b) : reject(new Error("生成图片失败")), "image/png"));
  return { canvas, blob, title: d.year + " 年度 AI 使用报告" };
}
