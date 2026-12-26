"""Public calendar periods, optional peak counters and backward compatibility."""
from datetime import date, datetime, timezone
from decimal import Decimal
from types import SimpleNamespace

import pytest
from pydantic import ValidationError
from sqlalchemy import select

from app import deepseek, public_projection, schemas
from app.models import DailyUsage, PriceVersion
from app.price_management import OfficialPriceImport
from app.services import derived_cost_microunits
from .test_price_management import issue, payload
from .test_public_community import _enable_alpha_public_board, _create_participant, _enroll_participant


def test_calendar_year_uses_org_zone_and_leap_day(monkeypatch):
    org = SimpleNamespace(default_timezone="Asia/Shanghai")
    monkeypatch.setattr(public_projection, "utcnow", lambda: datetime(2024, 12, 31, 16, tzinfo=timezone.utc))
    assert public_projection.period_bounds(org, "year") == (date(2025,1,1), date(2025,1,1))
    first, last = public_projection.period_bounds(org, "last_year")
    assert (last - first).days == 365 and first == date(2024,1,1)


def test_calendar_member_keeps_all_days_and_rank(harness):
    _enable_alpha_public_board(harness)
    user = _create_participant(harness)
    device = _enroll_participant(harness, user)
    public_id = user["participant"]["public_id"]
    day = public_projection.utcnow().astimezone(public_projection.ZoneInfo("Asia/Shanghai")).date()
    bucket = harness.usage_payload()["buckets"][0]
    assert harness.signed_post(device, harness.usage_payload()).status_code == 200
    response = harness.client.get(f"/api/v1/public/priced-members/{public_id}?period=year")
    assert response.status_code == 200
    actual = response.json()
    assert actual["start_date"] == f"{day.year}-01-01" and actual["end_date"] == day.isoformat()
    assert actual["rank"] == 1 and actual["daily_trend"][0]["date"] == bucket["date"]
    assert "deepseek_peak" not in response.text


@pytest.fixture
def fixed_day(monkeypatch):
    class Clock(datetime):
        @classmethod
        def now(cls, tz=None):
            return cls(2026, 12, 28, 3, tzinfo=timezone.utc)
    monkeypatch.setattr(schemas, "datetime", Clock)
    return "2026-12-28"


def test_peak_is_subset_and_rounded_once(harness, fixed_day):
    raw = dict(harness.usage_payload()["buckets"][0], date=fixed_day, model="deepseek-flash",
               input_tokens=1000000, cache_read_tokens=1000000, output_tokens=1000000, cache_write_tokens=0)
    peak = dict(input_tokens=500000, output_tokens=250000, cache_read_tokens=750000)
    price = PriceVersion(model="deepseek-flash", pricing_note=deepseek.RULE,
        effective_from=deepseek.FIRST_DAY, input_per_million=Decimal(".30"),
        output_per_million=Decimal("1.2"), cache_read_per_million=Decimal(".006"),
        cache_write_per_million=Decimal(0), cache_write_price_known=False)
    bucket = schemas.UsageBucket(**raw, deepseek_peak=peak)
    assert derived_cost_microunits(bucket, price) == 980250
    assert derived_cost_microunits(schemas.UsageBucket(**raw), price) is None
    for invalid in [dict(peak, input_tokens=True),dict(peak, timestamp=123),dict(peak, output_tokens=1000001),
                    dict(peak, cache_read_tokens=-1),{}]:
        with pytest.raises(ValidationError):
            schemas.UsageBucket(**raw, deepseek_peak=invalid)
    for invalid in [{"date":"2026-12-26"},{"model":"unknown"},{"timezone":"UTC"},{"model":"router/deepseek-flash"}]:
        with pytest.raises(ValidationError):
            schemas.UsageBucket(**(raw|invalid), deepseek_peak=peak)


def test_peak_persisted_and_legacy_catalog_excludes_new_scopes(harness):
    _enable_alpha_public_board(harness)
    _, headers, _ = issue(harness)
    user = _create_participant(harness)
    device = _enroll_participant(harness, user)
    report = harness.usage_payload()
    day = date.fromisoformat(report["buckets"][0]["date"])
    if not deepseek.FIRST_DAY <= day <= deepseek.LAST_DAY:
        pytest.skip("integration fixture outside verified tariff calendar")
    peak = dict(input_tokens=0, output_tokens=0, cache_read_tokens=0)
    raw = dict(report["buckets"][0], model="deepseek-flash", input_tokens=1000000,
               cache_read_tokens=0, output_tokens=0, cache_write_tokens=0)
    report["buckets"] = [raw | {"deepseek_peak":peak}, raw | {"tool":"Claude Code"}]
    assert harness.signed_post(device, report).status_code == 200
    version = payload(model="deepseek-flash", pricing_note=deepseek.RULE, input_per_million="0.30",
        output_per_million="1.2", cache_read_per_million="0.006", cache_write_per_million=None,
        effective_from=deepseek.FIRST_DAY.isoformat(), effective_basis="official_date",
        source_url="https://api-docs.deepseek.com/quick_start/pricing")
    helium = payload(model="gemini-helium-medium",tool="Antigravity",cache_write_per_million=None,
                     effective_from=deepseek.FIRST_DAY.isoformat(), effective_basis="official_date",
                     source_url="https://aistudio.google.com/docs/pricing")
    with pytest.raises(ValidationError):
        OfficialPriceImport(**(helium | {"tool":"*"}))
    for item in [version, helium]:
        response = harness.client.post("/api/v1/price-management/versions", headers=headers, json=item)
        assert response.status_code == 200, response.text
    with harness.session_factory() as db:
        rows = {r.tool:r for r in db.scalars(select(DailyUsage))}
        assert rows["Codex"].deepseek_peak == peak and rows["Codex"].cost_microunits == 150000
        assert rows["Claude Code"].cost_microunits is None
    old = harness.client.get("/api/v1/public/price-catalog?include_gemini=1").json()
    new = harness.client.get("/api/v1/public/price-catalog?include_gemini=1&include_beta19=1").json()
    assert not old["prices"]
    assert {row["model"] for row in new["prices"]} == {"deepseek-flash","gemini-helium-medium"}
    url = "/api/v1/public/priced-members/" + user["participant"]["public_id"] + "?period=year"
    member = harness.client.get(url)
    assert "deepseek_peak" not in member.text
    assert member.json()["totals"]["priced_tokens"] == "1000000"
    assert harness.signed_post(device, harness.usage_payload(buckets=[raw])).status_code == 200
    with harness.session_factory() as db:
        first = db.scalar(select(DailyUsage).where(DailyUsage.tool=="Codex"))
        assert first.cost_microunits == 150000 and first.deepseek_peak == peak

def test_candidate_file_validation_and_actual_price_imports(harness):
    import json
    from pathlib import Path
    from app.price_management import public_catalog
    prices = json.loads((Path(__file__).parents[2] / "config/beta19-price-candidates.json").read_text())
    _enable_alpha_public_board(harness)
    _, headers, _ = issue(harness)
    device = harness.enroll(admin_name="a_admin", user_name="a_member")
    report = harness.usage_payload()
    report["buckets"] = [dict(report["buckets"][0], tool="Antigravity", model="gemini-helium-medium",
                              cache_write_tokens=0, input_tokens=1000000, cache_read_tokens=0, output_tokens=0)]
    assert harness.signed_post(device,report).status_code == 200
    for candidate in prices:
        OfficialPriceImport(**candidate)
        result = harness.client.post("/api/v1/price-management/versions", headers=headers, json=candidate)
        assert result.status_code == 200, result.text
    with harness.session_factory() as db:
        row = db.scalar(select(DailyUsage))
        assert row.cost_microunits == 1500000
        assert len(public_catalog(db, row.org_id)["prices"]) == 4
        assert not public_catalog(db, row.org_id, legacy_client=True, include_gemini=True)["prices"]
