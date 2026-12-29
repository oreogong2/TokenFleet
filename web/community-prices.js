// Only render public fields. The ledger already priced each day using the
// applicable version. Looking up a rate must never re-price historical rows.
const day = /^\d{4}-\d{2}-\d{2}$/;
function rate(value) {
  if (value == null) return "未确认";
  const decimal = String(value);
  if (/^0E-\d+$/.test(decimal)) return "0";
  if (!/^\d{1,18}(?:\.\d{1,18})?$/.test(decimal)) return "未确认";
  return decimal.includes(".") ? decimal.replace(/0+$/, "").replace(/\.$/, "") : decimal;
}

export function publicRateRows(catalog) {
  if (catalog?.schema_version !== 1 || catalog.basis !== "standard_api_equivalent" ||
      !Array.isArray(catalog.prices)) throw new Error("invalid-public-rates");
  return catalog.prices.filter((row) =>
    typeof row?.model === "string" && row.model && typeof row.tool === "string" &&
    /^[A-Z]{3}$/.test(row.currency) && day.test(row.effective_from)
  ).map((row) => ({
    model: row.model, tool: row.pricing_note === "DeepSeek peak v1 / off-peak 50%"
      ? "峰时标准价，谷时半价" : row.tool === "*" ? "通用" : row.tool,
    currency: row.currency, effective: row.effective_from,
    rates: ["input", "output", "cache_read", "cache_write"].map(key => rate(row[`${key}_per_million`])),
  })).sort((a, b) => a.model.localeCompare(b.model) || a.tool.localeCompare(b.tool) ||
    b.effective.localeCompare(a.effective));
}

export function priceLookup(initialQuery, escape) {
  return `<details class="rank-rates" data-rate-panel>
    <summary>模型单价</summary>
    <div class="rank-rate-body">
      <label>查询模型或工具<input type="search" autocomplete="off" data-rate-search value="${escape(initialQuery)}" placeholder="例如 Gemini 或 gpt-6.3"></label>
      <p>每百万 Token 的公开 API 标准价。历史估价按使用当天的价格计算，未确认的费率不按零算。</p>
      <div data-rate-content role="status"></div>
    </div>
  </details>`;
}

export function renderRateTable(rows, query, escape) {
  const term = query.trim().toLowerCase();
  const found = rows.filter(row => `${row.model} ${row.tool}`.toLowerCase().includes(term));
  if (!found.length) return "<p>没有匹配的公开单价。可缩短关键词，或查看其他模型。</p>";
  return `<div class="rate-scroll" tabindex="0" aria-label="模型单价表，可滚动"><table>
    <thead><tr><th>模型与工具</th><th>币种</th><th>输入</th><th>输出</th><th>缓存读</th><th>缓存写</th><th>生效日期</th></tr></thead>
    <tbody>${found.map(row => `<tr><th scope="row">${escape(row.model)}<small>${escape(row.tool)}</small></th><td data-label="币种">${escape(row.currency)}</td>${row.rates.map((value, i) => `<td data-label="${["输入", "输出", "缓存读", "缓存写"][i]}">${escape(value)}</td>`).join("")}<td data-label="生效日期">${escape(row.effective)}</td></tr>`).join("")}</tbody>
  </table></div>`;
}
