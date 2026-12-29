import assert from "node:assert/strict";
import test from "node:test";
import { createCommunityApiClient } from "../community-api.js";
import { publicRateRows } from "../community-prices.js";
import { breakdownList, capabilityDirectory, publicTrend, renderError } from "../community-app.js";
import { normalizePublicMemberDetail, communityHref, parseCommunityRoute } from "../community-contract.js";
import { buildCommunityPosterModel } from "../community-poster.js";

test("an older server rejecting the year offers an explicit shorter range with the same filters", () => {
  const root = {};
  renderError(root, {status: 422}, {kind: "profile", publicId: "member-1"},
    {period: "365d", metric: "cost", tool: "Codex", model: "example-m"});
  assert.match(root.innerHTML, /近 365 天的榜单暂不可用/);
  assert.ok(root.innerHTML.includes("#/rank/p/member-1?period=90d&amp;metric=cost&amp;tool=Codex&amp;model=example-m"));
});

test("clearing the last filter overrides a direct annual deep link", () => {
  const location = new URL("https://team.example/rank?period=365d&metric=cost&tool=Codex");
  location.hash = "#/rank";
  assert.deepEqual(parseCommunityRoute(location).filters, {
    period: "today", metric: "tokens", tool: "", model: "",
  });
});

test("the public discovery limit does not turn a missing label into zero usage", () => {
  const labels = Array.from({length: 100}, (_, i) => "record-" + i);
  const html = capabilityDirectory({
    capabilityState: {status: "success", data: {
      tools: [], toolsTotal: 0, models: ["extra"], modelKeys: ["extra"], modelsTotal: 1,
    }},
    leaderboard: {availableTools: labels, availableModelKeys: labels, availableModels: labels},
    filters: {period: "365d"}, route: {kind: "leaderboard"},
  });
  assert.match(html, /extra<\/span><small>本期状态未确认/);
  assert.match(html, /Codex<\/span><small>本期状态未确认/);
});

test("a partially priced breakdown cannot show the unpriced badge", () => {
  const totals = {input_tokens: "100", priced_tokens: "50", unpriced: true,
    priced_costs_microunits: {USD: "1100000"}};
  const person = normalizePublicMemberDetail({public_id: "abc", totals,
    tool_distribution: [{name: "Codex", totals}]});
  const html = breakdownList(person.tools, "cost", person.cost);
  assert.match(html, /部分计价/);
  assert.match(html, /覆盖 50%/);
  assert.doesNotMatch(html, /is-unpriced|style="width:/);
});

test("annual URLs, both public reads and poster retain the rolling period", async () => {
  const filters = { period: "365d", metric: "cost", tool: "Gemini CLI", model: "gemini-4-neon" };
  const url = new URL(communityHref({ filters }), "https://team.example/");
  assert.deepEqual(parseCommunityRoute(url).filters, filters);
  const reads = [];
  const api = createCommunityApiClient({ baseUrl: "", fetchImpl: async (path, init) => {
    reads.push(path);
    assert.equal(init.credentials, "omit");
    return new Response("{}", { headers: { "content-type": "application/json" } });
  }});
  await api.leaderboard(filters);
  await api.member("one", filters);
  await api.prices();
  assert.match(reads[0], /priced-leaderboard\?period=365d&metric=cost&tool=Gemini\+CLI&model=gemini-4-neon/);
  assert.match(reads[1], /priced-members\/one\?period=365d&metric=cost/);
  assert.equal(reads[2], "/api/v1/public/price-catalog?include_gemini=1&include_cursor=1&include_beta19=1");
  const focus = normalizePublicMemberDetail({ public_id: "one", nickname: "A", rank: 1,
    totals: {input_tokens: "100", priced_tokens: "45", unpriced: true, priced_costs_microunits: {USD: "1230000"}} });
  const poster = buildCommunityPosterModel({ filters, focus, leaderboard: { participants: [focus] },
    publicUrl: "https://team.example/rank?period=365d" });
  assert.match(poster.subtitle, /近 365 天/);
  assert.equal(poster.focus.costValue, "部分 US$1.23");
});

test("catalog keeps historical versions and exact rates, ignoring credentials and notes", () => {
  const version = { tool: "*", model: "gpt-6.3-astra", currency: "USD", effective_from: "2026-08-01",
    input_per_million: "8.000", output_per_million: "40", cache_read_per_million: "0.075000",
    cache_write_per_million: null, pricing_note: "not displayed", id: "private" };
  const rows = publicRateRows({ schema_version: 1, basis: "standard_api_equivalent",
    prices: [version, {...version, effective_from: "2026-10-01", input_per_million: "0.000000"}] });
  assert.equal(rows.length, 2);
  assert.deepEqual(rows[0].rates, ["0", "40", "0.075", "未确认"]);
  assert.deepEqual(rows[1].rates, ["8", "40", "0.075", "未确认"]);
  assert.doesNotMatch(JSON.stringify(rows), /private|not displayed/);
  assert.throws(() => publicRateRows({ schema_version: 1, prices: [] }));
});

test("dense annual series uses one keyboard control and never fabricates missing dates", () => {
  const daily = Array.from({length: 365}, (_, index) => ({
    date: new Date(Date.UTC(2026, 0, index + 1)).toISOString().slice(0,10),
    totalTokens: String(index + 100), normTokens: "12",
  }));
  const html = publicTrend(daily, "tokens");
  assert.match(html, /max="364"/);
  assert.match(html, /2026-12-31/);
  assert.equal(html.includes('tabindex="0"'), false);
  assert.match(publicTrend([daily[0], daily[1], daily[364]], "norm"), /points="18\.0,[^ ]+ 20\.2,/);
});

import { yearSummary, yearReport } from "../community-year.js";

test("calendar report includes leap day, sparse months and exact large totals", () => {
  const person = normalizePublicMemberDetail({
    public_id:"pilot", nickname:"pilot", start_date:"2024-01-01", end_date:"2024-12-31",
    totals:{input_tokens:"9007199254740993",cache_read_tokens:"5"},
    daily_trend:[
      {date:"2024-02-29", totals:{input_tokens:"9007199254740993"}},
      {date:"2024-04-02", totals:{input_tokens:"0"}},
      {date:"2024-12-31", totals:{cache_read_tokens:"5"}},
    ],
  });
  const summary = yearSummary(person);
  assert.equal(summary.months[1],9007199254740993n);
  assert.equal(summary.months[11],5n);
  assert.equal(summary.active,2);
  assert.equal(summary.peak.date,"2024-02-29");
  assert.ok(!yearReport(person,"last_year",false,String).includes("share-year"));
  assert.equal(yearSummary({...person,totalTokens:"0"}),null);
  assert.equal(yearSummary({...person,dailyTrend:person.dailyTrend.concat(person.dailyTrend[1])}),null);
  assert.equal(yearSummary({...person,startDate:"2023-12-31"}),null);
  for (const period of ["year","last_year"]) {
    const route = parseCommunityRoute(new URL(communityHref({
      kind:"profile",publicId:"pilot",filters:{period}}),"https://team.example"));
    assert.equal(route.filters.period,period);
  }
});

import { sourceCommand } from "../community-install.js";
test("install commands use full pins, stop on failure, and never interpolate unusual origins", () => {
  const release = {version:"0.1.0-beta.19",commit:"a".repeat(40)};
  for (const windows of [false,true]) {
    const code = sourceCommand(release, "https://community.example.com", windows);
    assert.ok(code.includes("https://github.com/oreogong2/TokenFleet.git"));
    assert.equal(code.split(release.commit).length,2);
    assert.ok(code.includes("--single-branch --no-tags --branch v" + release.version));
    assert.ok(code.includes("refs/tags/v" + release.version + "^{commit}"));
    assert.ok(!code.includes("--depth"));
    assert.ok(code.includes("status --porcelain"));
    assert.ok(code.includes("release_identity.json"));
    assert.ok(code.indexOf("rev-parse HEAD") < code.indexOf(windows ? "install.ps1" : "install_from_source.sh"));
    assert.ok(code.includes(windows ? "$LASTEXITCODE" : "&&"));
    for (const origin of ["http://example.com","https://example.com/a","https://example.com;","https://user@example.com"]) {
      assert.throws(() => sourceCommand(release, origin, windows));
    }
    assert.throws(() => sourceCommand({...release,commit:"HEAD"}, "https://community.example.com", windows));
  }
});
