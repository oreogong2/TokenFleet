from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from .test_public_community import (
    _bucket, _create_participant, _enable_alpha_public_board, _enroll_participant, _issue_share_grant,
)

URL = "/api/v1/devices/me/overview"


def test_private_usage_includes_only_own_devices_and_matching_days(harness):
    first = harness.enroll(admin_name="a_admin", user_name="a_member")
    second = harness.enroll(admin_name="a_admin", user_name="a_member")
    other = harness.enroll(admin_name="b_admin", user_name="b_member")
    day = datetime.now(ZoneInfo("Asia/Shanghai")).date()

    def upload(device, when, value, model="demo"):
        bucket = _bucket(harness, usage_date=when, model=model, input_tokens=value,
                         output_tokens=0, cache_read_tokens=0, cache_write_tokens=0)
        assert harness.signed_post(device, harness.usage_payload(buckets=[bucket])).status_code == 200

    upload(first, day, 50)
    upload(first, day - timedelta(days=7), 35)
    upload(second, day, 100)
    upload(other, day, 5000, "other-model")
    result = harness.signed_get(first, URL)
    assert result.status_code == 200 and "no-store" in result.headers["cache-control"]
    payload = result.json()
    assert payload["week"] == "150" and payload["prior_week"] == "35"
    assert payload["gain"] == "115" and payload["fastest_model"] == "demo"
    assert payload["active_days"] == 2 and payload["daily_average"] == "6"
    assert len(payload["months"]) == 12 and payload["cache_tenths"] == 0
    assert len(payload["devices"]) == 2
    assert {row["current"]: row["today"] for row in payload["devices"]} == {True:"50",False:"100"}
    assert not any(s in result.text for s in (first.id, first.public_id, first.secret, second.id, "other-model"))
    assert harness.client.get(URL).status_code != 200
    assert harness.signed_get(other,URL).json()["week"] == "5000"


def test_prior_day_member_can_share_annual_but_empty_member_cannot(harness):
    _enable_alpha_public_board(harness)
    member = _create_participant(harness)
    device = _enroll_participant(harness, member)
    assert _issue_share_grant(harness, device).status_code == 403
    yesterday = datetime.now(timezone.utc).astimezone(ZoneInfo("Asia/Shanghai")).date() - timedelta(days=1)
    assert harness.signed_post(device,harness.usage_payload(buckets=[_bucket(harness, usage_date=yesterday)])).status_code == 200
    assert harness.signed_get(device, "/api/v1/devices/me/community-rank").json()["rank"] is None
    grant = _issue_share_grant(harness, device)
    assert grant.status_code == 201
    path = "/api/v1/public/community-share-grants/redeem"
    body = {"grant":grant.json()["grant"]}
    assert harness.client.post(path,json=body).json() == {"public_id":member["participant"]["public_id"]}
    assert harness.client.post(path,json=body).status_code == 403

def test_zero_corrections_do_not_consume_personal_summary_limit(harness):
    from dataclasses import replace

    device = harness.enroll(admin_name="a_admin", user_name="a_member")
    empty = _bucket(harness, input_tokens=0, output_tokens=0, cache_read_tokens=0, cache_write_tokens=0)
    report = harness.usage_payload(buckets=[
        dict(empty, model="zero-a"), dict(empty, model="zero-b"),
        dict(empty, model="positive", input_tokens=100)
    ])
    assert harness.signed_post(device, report).status_code == 200
    harness.app.state.settings = replace(harness.app.state.settings, public_max_scan_rows=1)
    result = harness.signed_get(device, URL)
    assert result.status_code == 200
    assert result.json()["year"] == "100"
    extra = harness.usage_payload(buckets=[dict(empty, model="another", input_tokens=10)])
    assert harness.signed_post(device, extra).status_code == 200
    assert harness.signed_get(device, URL).status_code == 422
