from dataclasses import replace
from datetime import date, timedelta

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import inspect, select

from app.database import build_engine
from app.models import DailyUsage, PriceManagementCredential, PriceVersion, User, utcnow
from .test_batch2_pricing import uploaded_row, state


def issue(harness, user='a_admin'):
    response = harness.client.post('/api/v1/price-management/credentials',
        headers=harness.auth(user), json={'expires_in_days': 30})
    assert response.status_code == 201, response.text
    assert response.headers['cache-control'] == 'no-store'
    body = response.json()
    return body['id'], {'Authorization': 'Bearer ' + body['credential']}, body['credential']


def payload(**overrides):
    result = dict(tool='*', model='gpt-6-astra', currency='USD', public_estimate=True,
        input_per_million='10', output_per_million='50', cache_read_per_million='1',
        cache_write_per_million='12.5', effective_basis='ledger_first_seen',
        source_url='https://developers.openai.com/api/docs/pricing',
        source_checked_at=date.today().isoformat())
    result.update(overrides)
    return result


def test_price_credential_is_hash_only_and_cannot_use_other_admin_routes(harness):
    cid, headers, token = issue(harness)
    with harness.session_factory() as session:
        row = session.get(PriceManagementCredential, cid)
        assert len(row.token_hash) == 64 and row.token_hash != token
    for path in ('/api/v1/devices', '/api/v1/users', '/api/v1/dashboard/usage', '/api/v1/prices'):
        assert harness.client.get(path, headers=headers).status_code == 401
    for path, body in (
        ('/api/v1/price-management/credentials', {}),
        ('/api/v1/prices/reprice', {'start_date': date.today().isoformat(), 'end_date': date.today().isoformat()}),
        ('/api/v1/enrollment-tokens', {'user_id': harness.users['a_member'].id}),
    ):
        assert harness.client.post(path, headers=headers, json=body).status_code == 401
    assert harness.client.delete('/api/v1/price-management/credentials/' + cid, headers=headers).status_code == 401
    assert harness.client.get('/api/v1/price-management/missing', headers=headers).status_code == 200


def test_credential_issuance_and_revocation_are_admin_and_org_scoped(harness):
    assert harness.client.post('/api/v1/price-management/credentials',
        headers=harness.auth('a_member'), json={}).status_code == 403
    cid, headers, _ = issue(harness)
    assert harness.client.delete('/api/v1/price-management/credentials/' + cid,
        headers=harness.auth('b_admin')).status_code == 404
    assert harness.client.delete('/api/v1/price-management/credentials/' + cid,
        headers=harness.auth('a_admin')).status_code == 204
    assert harness.client.get('/api/v1/price-management/missing', headers=headers).status_code == 401


@pytest.mark.parametrize('condition', ['expired', 'owner_disabled', 'owner_demoted'])
def test_revoked_authority_never_survives_in_a_price_credential(harness, condition):
    cid, headers, _ = issue(harness)
    with harness.session_factory() as session:
        if condition == 'expired':
            session.get(PriceManagementCredential, cid).expires_at = utcnow() - timedelta(seconds=1)
        elif condition == 'owner_disabled':
            session.get(User, harness.users['a_admin'].id).is_active = False
        else:
            from app.models import UserRole
            session.get(User, harness.users['a_admin'].id).role = UserRole.MEMBER
        session.commit()
    assert harness.client.get('/api/v1/price-management/missing', headers=headers).status_code == 401


def test_official_import_resolves_first_seen_and_backfills_only_missing_exact(harness):
    missing, day = uploaded_row(harness, model='cb-gpt-6-astra')
    fallback, _ = uploaded_row(harness, model='gpt-6-astra', completeness='fallback_estimate')
    deleted, _ = uploaded_row(harness, model='gpt-6-astra')
    existing, _ = uploaded_row(harness, model='gpt-6-astra')
    with harness.session_factory() as session:
        session.get(DailyUsage, deleted).is_deleted = True
        # A cost already present is preserved even without a complete reference.
        row = session.get(DailyUsage, existing)
        row.cost_currency, row.cost_microunits = 'USD', 777
        session.commit()
    before = state(harness)
    _, headers, _ = issue(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers, json=payload())
    assert response.status_code == 200, response.text
    receipt = response.json()
    assert receipt['effective_from'] == day.isoformat()
    assert receipt['effective_basis'] == 'ledger_first_seen'
    assert receipt['backfill']['changed_rows'] == 1
    after = state(harness)
    assert after[missing]['cost_microunits'] == 6825
    for rid in (fallback, deleted, existing):
        assert after[rid] == before[rid]
    for rid in before:
        for key in before[rid]:
            if key not in ('price_version_id', 'cost_microunits', 'cost_currency', 'updated_at'):
                assert after[rid][key] == before[rid][key]
    again = harness.client.post('/api/v1/price-management/versions', headers=headers, json=payload())
    assert again.status_code == 200 and again.json()['created'] is False
    assert again.json()['backfill']['changed_rows'] == 0 and state(harness) == after
    conflict = harness.client.post('/api/v1/price-management/versions', headers=headers,
                                  json=payload(input_per_million='99'))
    assert conflict.status_code == 409 and state(harness) == after


def test_official_date_takes_precedence_without_backdating_to_ledger(harness):
    missing, day = uploaded_row(harness, model='gpt-6-astra')
    _, headers, _ = issue(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers,
        json=payload(effective_basis='official_date', effective_from=(day + timedelta(days=1)).isoformat()))
    assert response.status_code == 200
    assert response.json()['backfill']['changed_rows'] == 0
    assert state(harness)[missing]['price_version_id'] is None


@pytest.mark.parametrize('overrides', [
    {'source_url': 'https://pricing.example.com/models'},
    {'source_url': 'https://developers.openai.com.evil.test/api/docs/pricing'},
    {'source_url': 'https://developers.openai.com/api/docs/pricing?access_token=example'},
    {'source_url': 'http://developers.openai.com/api/docs/pricing'},
    {'model': 'custom-local:gpt-6-astra'}, {'model': 'claude-fable-5-1'},
    {'effective_basis': 'official_date'}, {'effective_from': date.today().isoformat()},
    {'source_checked_at': (date.today() + timedelta(days=1)).isoformat()},
    {'public_estimate': False}, {'unpriced_only': False}, {'org_id': 'other'}, {'apply': True},
])
def test_import_cannot_override_scope_or_invent_an_official_source(harness, overrides):
    _, headers, _ = issue(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers,
                                  json=payload(**overrides))
    assert response.status_code == 422


def test_public_catalog_is_versioned_and_does_not_publish_private_or_legacy_prices(harness):
    harness.app.state.settings = replace(harness.app.state.settings, public_org_slug='alpha')
    empty = harness.client.get('/api/v1/public/price-catalog')
    assert empty.status_code == 200 and empty.json()['prices'] == []
    _, headers, _ = issue(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers,
        json=payload(effective_basis='official_date', effective_from=date.today().isoformat()))
    assert response.status_code == 200, response.text
    response = harness.client.get('/api/v1/public/price-catalog')
    body = response.json()
    assert body['version'] != empty.json()['version'] and len(body['prices']) == 1
    assert all(k not in str(body) for k in ('org_id', 'user_id', 'created_by_user_id', 'token_hash'))
    assert harness.client.get('/api/v1/public/price-catalog',
        headers={'If-None-Match': response.headers['etag']}).status_code == 304
    other = harness.client.get('/api/v1/price-management/catalog', headers=harness.auth('b_admin'))
    assert other.status_code == 200 and other.json()['prices'] == []
    pid = body['prices'][0]['id']
    harness.client.patch('/api/v1/prices/' + pid, headers=harness.auth('a_admin'),
                         json={'public_estimate': False})
    hidden = harness.client.get('/api/v1/public/price-catalog')
    assert hidden.json()['revision'] > body['revision']
    assert hidden.json()['prices'] == [] and hidden.headers['etag'] != empty.headers['etag']


def test_inventory_is_private_and_organization_scoped(harness):
    _, day = uploaded_row(harness, model='cb-gpt-6-astra')
    _, headers, _ = issue(harness)
    response = harness.client.get('/api/v1/price-management/missing', headers=headers)
    assert response.status_code == 200
    assert response.json()['models'][0]['first_seen'] == day.isoformat()
    assert response.json()['models'][0]['model'] == 'gpt-6-astra'
    assert harness.client.get('/api/v1/price-management/missing').status_code == 401
    assert harness.client.get('/api/v1/price-management/missing',
        headers=harness.auth('a_member')).status_code == 403
    assert harness.client.get('/api/v1/price-management/missing',
        headers=harness.auth('b_admin')).json()['models'] == []
    assert all(k not in response.text for k in ('user_id', 'device_id', 'email'))


def test_additive_migration_preserves_existing_ledger_schema(tmp_path):
    from pathlib import Path
    server = Path(__file__).resolve().parents[1]
    config = Config(str(server / 'alembic.ini'))
    config.attributes['database_url'] = 'sqlite:///' + str(tmp_path / 'migration.db')
    command.upgrade(config, '9a342e52bb08')
    engine = build_engine(config.attributes['database_url'])
    old_columns = {c['name'] for c in inspect(engine).get_columns('daily_usage')}
    command.upgrade(config, 'head')
    assert {c['name'] for c in inspect(engine).get_columns('daily_usage')} == old_columns | {'deepseek_peak'}
    assert {'source_url', 'source_checked_at', 'effective_basis'} <= {
        c['name'] for c in inspect(engine).get_columns('price_versions')}
    assert 'price_management_credentials' in inspect(engine).get_table_names()
    command.downgrade(config, '9a342e52bb08')
    assert {c['name'] for c in inspect(engine).get_columns('daily_usage')} == old_columns
    assert 'price_management_credentials' not in inspect(engine).get_table_names()
    engine.dispose()


def test_verified_catalog_supersedes_legacy_public_rate_but_preserves_priced_history(harness):
    from .test_batch2_pricing import price
    old = price(harness, model='gpt-6-astra', rate='99')
    rid, day = uploaded_row(harness, model='gpt-6-astra')
    before = state(harness)
    _, headers, _ = issue(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers, json=payload())
    assert response.status_code == 200 and state(harness)[rid] == before[rid]
    assert state(harness)[rid]['price_version_id'] == old
    new, _ = uploaded_row(harness, model='gpt-6-astra')
    assert state(harness)[new]['price_version_id'] == response.json()['price_version_id']
    assert state(harness)[new]['cost_microunits'] == 6825


def test_device_catalog_is_signed_and_bound_to_its_organization(harness):
    _, headers, _ = issue(harness)
    assert harness.client.post('/api/v1/price-management/versions', headers=headers,
        json=payload(effective_basis='official_date', effective_from=date.today().isoformat())).status_code == 200
    a = harness.enroll(admin_name='a_admin', user_name='a_member')
    b = harness.enroll(admin_name='b_admin', user_name='b_member')
    path = '/api/v1/device/price-catalog'
    assert harness.client.get(path).status_code == 401
    assert len(harness.signed_get(a, path).json()['prices']) == 1
    assert harness.signed_get(b, path).json()['prices'] == []


@pytest.mark.parametrize('kind', ['read', 'write'])
def test_explicit_unknown_cache_rate_is_not_zero_and_completion_only_backfills_missing(harness, kind):
    harness.app.state.settings = replace(harness.app.state.settings, public_org_slug='alpha')
    def upload(count):
        device = harness.enroll(admin_name='a_admin', user_name='a_member')
        report = harness.usage_payload()
        report['buckets'][0].update(model='gpt-6-astra', input_tokens=100,
            output_tokens=10, cache_read_tokens=0, cache_write_tokens=0)
        report['buckets'][0]['cache_' + kind + '_tokens'] = count
        assert harness.signed_post(device, report).status_code == 200
        with harness.session_factory() as session:
            row = session.scalar(select(DailyUsage).where(DailyUsage.device_id == device.id))
            return row.id
    eligible = upload(0)
    conditional = upload(3)
    before = state(harness)
    _, headers, _ = issue(harness)
    key = 'cache_' + kind + '_per_million'
    request = payload(**{key: None})
    first = harness.client.post('/api/v1/price-management/versions', headers=headers, json=request)
    assert first.status_code == 200, first.text
    assert first.json()['backfill']['changed_rows'] == 1
    after = state(harness)
    assert after[eligible]['cost_microunits'] == 1500
    assert after[conditional] == before[conditional]
    catalog = harness.client.get('/api/v1/public/price-catalog').json()
    assert catalog['prices'][0][key] is None
    missing = harness.client.get('/api/v1/price-management/missing', headers=headers).json()
    assert missing['models'][0]['catalog_backfillable_rows'] == 0
    admin = harness.client.get('/api/v1/prices', headers=harness.auth('a_admin')).json()
    assert admin[0][key] is None and admin[0]['cache_' + kind + '_price_known'] is False
    # Future ingestion with the same conditional rate also stays truly unpriced.
    future = upload(3)
    assert state(harness)[future]['price_version_id'] is None
    completed = harness.client.post('/api/v1/price-management/versions', headers=headers, json=payload())
    assert completed.status_code == 200, completed.text
    assert completed.json()['created'] is False
    assert completed.json()['backfill']['changed_rows'] == 2
    filled = state(harness)
    assert filled[eligible] == after[eligible]  # originally priced rows are frozen
    expected = 1503 if kind == 'read' else 1538
    assert filled[conditional]['cost_microunits'] == expected
    assert filled[future]['cost_microunits'] == expected
    assert harness.client.get('/api/v1/public/price-catalog').json()['revision'] == catalog['revision'] + 1
    for rid in (eligible, conditional):
        for field in before[rid]:
            if field not in ('price_version_id', 'cost_microunits', 'cost_currency', 'updated_at'):
                assert filled[rid][field] == before[rid][field]
    retry = harness.client.post('/api/v1/price-management/versions', headers=headers, json=payload())
    assert retry.status_code == 200 and retry.json()['backfill']['changed_rows'] == 0
    assert state(harness) == filled
    for invalid in (request, payload(input_per_million='9')):
        assert harness.client.post('/api/v1/price-management/versions', headers=headers, json=invalid).status_code == 409
        assert state(harness) == filled


def test_full_public_correction_clears_guessed_cache_cost_but_weekly_preserves_it(harness):
    from .test_batch2_pricing import price, preview, apply_preview
    old = price(harness, model='gpt-6-astra', rate='99')
    rid, day = uploaded_row(harness, model='gpt-6-astra')
    before = state(harness)
    _, headers, _ = issue(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers,
                                  json=payload(cache_write_per_million=None))
    assert response.status_code == 200 and state(harness) == before
    dry = preview(harness, day, unpriced_only=False)
    assert dry['changed_rows'] == 1 and dry['no_price_rows'] == 1
    assert dry['priced_tokens_after'] == '0' and state(harness) == before
    result = apply_preview(harness, day, dry, unpriced_only=False)
    assert result['changed_rows'] == 1
    row = state(harness)[rid]
    assert row['price_version_id'] is row['cost_microunits'] is row['cost_currency'] is None
    for key in before[rid]:
        if key not in ('price_version_id', 'cost_microunits', 'cost_currency', 'updated_at'):
            assert row[key] == before[rid][key]


def test_verified_catalog_does_not_fall_back_to_an_unlisted_legacy_model(harness):
    from .test_batch2_pricing import price
    legacy = price(harness, model='gpt-5', rate='99')
    from .test_pricing import _price_payload
    other_payload = _price_payload(effective_from=date.today().isoformat())
    other_payload['public_estimate'] = True
    other = harness.client.post('/api/v1/prices', headers=harness.auth('b_admin'), json=other_payload)
    assert other.status_code == 201
    old, _ = uploaded_row(harness, model='gpt-5')
    before = state(harness)
    _, headers, _ = issue(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers,
        json=payload(effective_basis='official_date', effective_from=date.today().isoformat()))
    assert response.status_code == 200 and state(harness)[old] == before[old]
    new, _ = uploaded_row(harness, model='gpt-5')
    row = state(harness)[new]
    assert row['price_version_id'] is row['cost_microunits'] is row['cost_currency'] is None
    assert before[old]['price_version_id'] == legacy
    # Another organization's unverified catalog is not affected.
    with harness.session_factory() as session:
        from app.pricing import find_price
        assert find_price(session, org_id=harness.users['b_admin'].org_id,
            tool='Codex', model='gpt-5', usage_date=date.today()).id == other.json()['id']


def test_full_correction_removes_legacy_estimate_for_unlisted_model_only(harness):
    from .test_batch2_pricing import price, preview, apply_preview
    price(harness, model='gpt-5', rate='99')
    rid, day = uploaded_row(harness, model='gpt-5')
    private_price = price(harness, model='private-model', public=False)
    private, _ = uploaded_row(harness, model='private-model')
    before = state(harness)
    _, headers, _ = issue(harness)
    assert harness.client.post('/api/v1/price-management/versions', headers=headers,
        json=payload(effective_basis='official_date', effective_from=day.isoformat())).status_code == 200
    weekly = preview(harness, day)
    assert weekly['changed_rows'] == 0 and state(harness) == before
    dry = preview(harness, day, unpriced_only=False)
    assert dry['changed_rows'] == 1 and dry['no_price_rows'] == 1
    assert dry['priced_tokens_after'] == '0' and state(harness) == before
    apply_preview(harness, day, dry, unpriced_only=False)
    after = state(harness)
    assert after[rid]['price_version_id'] is after[rid]['cost_microunits'] is after[rid]['cost_currency'] is None
    assert after[private] == before[private] and after[private]['price_version_id'] == private_price
    for key in before[rid]:
        if key not in ('price_version_id', 'cost_microunits', 'cost_currency', 'updated_at'):
            assert after[rid][key] == before[rid][key]
    assert preview(harness, day, unpriced_only=False)['changed_rows'] == 0


@pytest.mark.parametrize('model', ['gpt-5.6-sol', 'gpt-5.6'])
def test_verified_historical_prices_and_official_promotion_boundary(harness, model):
    from decimal import Decimal
    from app.pricing import find_price
    admin = harness.auth('a_admin')
    old_request = payload(model=model, input_per_million='5', output_per_million='30',
        cache_read_per_million='0.5', cache_write_per_million='6.25',
        effective_basis='historical_verified', effective_from='2026-02-01',
        source_checked_at='2026-08-14', pricing_note='2026-08-14 官方页已核对的历史价格')
    old = harness.client.post('/api/v1/price-management/versions', headers=admin, json=old_request)
    assert old.status_code == 200, old.text
    promo = harness.client.post('/api/v1/price-management/versions', headers=admin,
        json=payload(model=model, input_per_million='4', output_per_million='20',
            cache_read_per_million='0.4', cache_write_per_million='5',
            effective_basis='official_date', effective_from='2026-08-21'))
    assert promo.status_code == 200, promo.text
    with harness.session_factory() as session:
        for day, rate in [('2026-08-14', '5'), ('2026-08-20', '5'), ('2026-08-21', '4'), ('2026-09-26', '4')]:
            price = find_price(session, org_id=harness.users['a_admin'].org_id,
                tool='Codex', model=model, usage_date=date.fromisoformat(day))
            assert price.input_per_million == Decimal(rate)
        previous = session.get(PriceVersion, old.json()['price_version_id'])
        assert previous.effective_from == date(2026, 2, 1)
        assert previous.input_per_million == Decimal('5')
        assert previous.output_per_million == Decimal('30')
        assert previous.source_checked_at == date(2026, 8, 14)
    # Replaying the historical version is safe after a newer promotion exists.
    again = harness.client.post('/api/v1/price-management/versions', headers=admin, json=old_request)
    assert again.status_code == 200 and not again.json()['created']


def test_weekly_credential_cannot_retroactively_replace_verified_history(harness):
    _, day = uploaded_row(harness, model='gpt-6-astra')
    original = payload(effective_basis='official_date', effective_from=(day - timedelta(days=2)).isoformat())
    assert harness.client.post('/api/v1/price-management/versions',
        headers=harness.auth('a_admin'), json=original).status_code == 200
    _, headers, _ = issue(harness)
    before = state(harness)
    for changed in [payload(input_per_million='11'),
                    dict(original, input_per_million='11', effective_from=day.isoformat())]:
        assert harness.client.post('/api/v1/price-management/versions', headers=headers, json=changed).status_code == 409
    historical = dict(original, effective_basis='historical_verified', pricing_note='retained evidence')
    assert harness.client.post('/api/v1/price-management/versions', headers=headers, json=historical).status_code == 403
    changed = payload(input_per_million='11', effective_basis='first_observed',
        effective_from=date.today().isoformat(), source_checked_at=date.today().isoformat())
    result = harness.client.post('/api/v1/price-management/versions', headers=headers, json=changed)
    assert result.status_code == 200 and result.json()['backfill']['changed_rows'] == 0
    assert state(harness) == before
    from app.pricing import find_price
    from decimal import Decimal
    with harness.session_factory() as session:
        previous = find_price(session, org_id=harness.users['a_admin'].org_id, tool='Codex',
            model='gpt-6-astra', usage_date=date.today() - timedelta(days=1))
        current = find_price(session, org_id=harness.users['a_admin'].org_id, tool='Codex',
            model='gpt-6-astra', usage_date=date.today())
        assert previous.input_per_million == Decimal('10')
        assert current.input_per_million == Decimal('11')


def test_one_hour_claude_estimate_prices_old_unsplit_writes_and_records_note(harness):
    from decimal import Decimal
    from app.services import derived_cost_microunits
    from app.schemas import UsageBucket
    from app.pricing import find_price
    import json, hashlib
    harness.app.state.settings = replace(harness.app.state.settings, public_org_slug='alpha')
    request = payload(model='claude-sonnet-5', input_per_million='2', output_per_million='10',
        cache_read_per_million='0.2', cache_write_per_million='4',
        effective_basis='historical_verified', effective_from='2026-02-01',
        source_checked_at='2026-08-14', source_url='https://platform.claude.com/docs/en/about-claude/pricing',
        pricing_note='缓存写入按 1 小时档估算')
    response = harness.client.post('/api/v1/price-management/versions', headers=harness.auth('a_admin'), json=request)
    assert response.status_code == 200, response.text
    with harness.session_factory() as session:
        price = find_price(session, org_id=harness.users['a_admin'].org_id, tool='Claude Code',
            model='claude-sonnet-5', usage_date=date(2026, 8, 20))
        assert price.cache_write_per_million == Decimal('4')
        bucket = harness.usage_payload()['buckets'][0]
        bucket.update(model='claude-sonnet-5', input_tokens=0, output_tokens=0,
            cache_read_tokens=0, cache_write_tokens=1_000_000)
        assert derived_cost_microunits(UsageBucket.model_validate(bucket), price) == 4_000_000
    body = harness.client.get('/api/v1/public/price-catalog').json()
    assert body['prices'][0]['pricing_note'] == '缓存写入按 1 小时档估算'
    claimed = body.pop('version')
    canonical = json.dumps(body, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()
    assert hashlib.sha256(canonical).hexdigest() == claimed


@pytest.mark.parametrize('host', ['cursor.com', 'prod.cursor.com'])
@pytest.mark.parametrize('model', ['composer-2.5', 'composer-2.5-fast'])
def test_cursor_official_page_accepts_only_billed_variants(host, model):
    from app.price_management import OfficialPriceImport
    result = OfficialPriceImport.model_validate(payload(
        tool='Cursor', model=model,
        source_url=f'https://{host}/docs/models/cursor-composer-2-5',
        cache_write_per_million=None))
    assert result.tool == 'Cursor' and result.model == model


@pytest.mark.parametrize('overrides', [
    {'tool': '*'}, {'tool': 'Codex'}, {'model': 'composer-2.5-thinking'},
    {'model': 'composer-2.6'}, {'model': 'cursor-composer-2.5'},
    {'model': 'gpt-6-astra'},
    {'source_url': 'https://cursor.com.evil.test/docs/models/cursor-composer-2-5'},
    {'source_url': 'https://cursor.com/docs/models/cursor-composer-2-5?invite_token=example'},
    {'source_url': 'https://cursor.com/docs/models'},
    {'source_url': 'https://cursor.com/blog/composer-2-5'},
    {'source_url': 'https://developers.openai.com/api/docs/pricing'},
])
def test_cursor_source_rejects_ambiguous_models_and_widened_scope(harness, overrides):
    _, headers, _ = issue(harness)
    request = payload(tool='Cursor', model='composer-2.5',
        source_url='https://cursor.com/docs/models/cursor-composer-2-5',
        cache_write_per_million=None)
    request.update(overrides)
    before = state(harness)
    response = harness.client.post('/api/v1/price-management/versions', headers=headers, json=request)
    assert response.status_code == 422 and state(harness) == before


def test_cursor_standard_and_fast_backfill_only_matching_unpriced_exact_rows(harness):
    harness.app.state.settings = replace(harness.app.state.settings, public_org_slug='alpha')

    def upload(model, *, tool='Cursor', completeness='exact', cache_write=0):
        device = harness.enroll(admin_name='a_admin', user_name='a_member')
        report = harness.usage_payload()
        report['buckets'][0].update(tool=tool, model=model, completeness=completeness,
            input_tokens=1_000_000, output_tokens=1_000_000,
            cache_read_tokens=1_000_000, cache_write_tokens=cache_write)
        assert harness.signed_post(device, report).status_code == 200
        with harness.session_factory() as session:
            row = session.scalar(select(DailyUsage).where(DailyUsage.device_id == device.id))
            return row.id, row.usage_date

    standard, day = upload('composer-2.5')
    fast, _ = upload('composer-2.5-fast')
    sdk, _ = upload('composer-2.5', tool='Codex')
    cache_unknown, _ = upload('composer-2.5', cache_write=1)
    fallback, _ = upload('composer-2.5', completeness='fallback_estimate')
    other_variant, _ = upload('composer-2.5-thinking')
    existing, _ = upload('composer-2.5')
    deleted, _ = upload('composer-2.5-fast')
    with harness.session_factory() as session:
        row = session.get(DailyUsage, existing)
        row.cost_currency, row.cost_microunits = 'USD', 777
        session.get(DailyUsage, deleted).is_deleted = True
        session.commit()
    before = state(harness)
    _, headers, _ = issue(harness)
    requests = [payload(tool='Cursor', model=model,
        input_per_million=input_rate, output_per_million=output_rate,
        cache_read_per_million=read_rate, cache_write_per_million=None,
        effective_basis='official_date', effective_from=day.isoformat(),
        source_url='https://cursor.com/docs/models/cursor-composer-2-5')
        for model, input_rate, output_rate, read_rate in (
            ('composer-2.5', '0.5', '2.5', '0.2'),
            ('composer-2.5-fast', '3', '15', '0.5'))]
    for request in requests:
        result = harness.client.post('/api/v1/price-management/versions', headers=headers, json=request)
        assert result.status_code == 200, result.text
        assert result.json()['backfill']['changed_rows'] == 1
        assert result.json()['backfill']['unpriced_only'] is True
    after = state(harness)
    assert after[standard]['cost_microunits'] == 3_200_000
    assert after[fast]['cost_microunits'] == 18_500_000
    for rid in (sdk, cache_unknown, fallback, other_variant, existing, deleted):
        assert after[rid] == before[rid]
    for rid in (standard, fast):
        for field in before[rid]:
            if field not in ('price_version_id', 'cost_microunits', 'cost_currency', 'updated_at'):
                assert after[rid][field] == before[rid][field]
    catalog = harness.client.get('/api/v1/price-management/catalog', headers=headers).json()
    assert {(p['tool'], p['model']) for p in catalog['prices']} == {
        ('Cursor', 'composer-2.5'), ('Cursor', 'composer-2.5-fast')}
    assert all(p['cache_write_per_million'] is None for p in catalog['prices'])
    for request in requests:
        retry = harness.client.post('/api/v1/price-management/versions', headers=headers, json=request)
        assert retry.status_code == 200 and not retry.json()['created']
        assert retry.json()['backfill']['changed_rows'] == 0
    assert state(harness) == after


def test_new_sources_do_not_break_beta15_catalog_hash_etag_or_other_price_updates(harness):
    import hashlib
    import json
    from urllib.parse import urlsplit
    from app.price_management import LEGACY_CLIENT_SOURCE_HOSTS

    harness.app.state.settings = replace(harness.app.state.settings, public_org_slug='alpha')

    _, day = uploaded_row(harness, model='gpt-6-astra')
    _, headers, _ = issue(harness)
    assert harness.client.post('/api/v1/price-management/versions', headers=headers,
        json=payload(effective_basis='official_date',
                     effective_from=(day - timedelta(days=1)).isoformat())).status_code == 200
    initial = harness.client.get('/api/v1/public/price-catalog')
    cursor = payload(tool='Cursor', model='composer-2.5',
        cache_write_per_million=None, effective_basis='official_date',
        effective_from=day.isoformat(), source_url='https://cursor.com/docs/models/cursor-composer-2-5')
    assert harness.client.post('/api/v1/price-management/versions', headers=headers,
                               json=cursor).status_code == 200
    full = harness.client.get('/api/v1/price-management/catalog', headers=headers).json()
    public = harness.client.get('/api/v1/public/price-catalog')
    body = public.json()
    assert len(full['prices']) == 2 and len(body['prices']) == 1
    web_catalog = harness.client.get('/api/v1/public/price-catalog?include_gemini=1&include_cursor=1',
                                     headers={'If-None-Match': public.headers['etag']})
    assert web_catalog.status_code == 200
    assert web_catalog.json() == full
    assert harness.client.get('/api/v1/public/price-catalog?include_gemini=1').json() == body
    assert body['prices'] == initial.json()['prices']
    assert body['revision'] == full['revision'] > initial.json()['revision']
    assert body['version'] != full['version']
    assert all(urlsplit(p['source_url']).hostname in LEGACY_CLIENT_SOURCE_HOSTS for p in body['prices'])
    unsigned = {k: v for k, v in body.items() if k != 'version'}
    assert hashlib.sha256(json.dumps(unsigned, ensure_ascii=False, sort_keys=True,
        separators=(',', ':')).encode()).hexdigest() == body['version']
    assert public.headers['etag'] == '"' + body['version'] + '"'
    assert harness.client.get('/api/v1/public/price-catalog',
        headers={'If-None-Match': initial.headers['etag']}).status_code == 200
    assert harness.client.get('/api/v1/public/price-catalog',
        headers={'If-None-Match': public.headers['etag']}).status_code == 304
    a = harness.enroll(admin_name='a_admin', user_name='a_member')
    b = harness.enroll(admin_name='b_admin', user_name='b_member')
    assert harness.signed_get(a, '/api/v1/device/price-catalog').json() == body
    assert harness.signed_get(a, '/api/v1/device/price-catalog/extended').json() == body
    assert harness.signed_get(b, '/api/v1/device/price-catalog').json()['prices'] == []
    assert harness.client.get('/api/v1/price-management/catalog',
        headers=harness.auth('b_admin')).json()['prices'] == []
    assert all(k not in public.text for k in ('org_id', 'user_id', 'device_id', 'email', 'token_hash'))
    # A later supported-source price still reaches the unchanged beta.15 endpoint.
    updated = payload(effective_basis='first_observed', effective_from=day.isoformat(),
                      source_checked_at=day.isoformat(), input_per_million='11')
    assert harness.client.post('/api/v1/price-management/versions', headers=headers,
                               json=updated).status_code == 200
    after = harness.client.get('/api/v1/public/price-catalog').json()
    assert len(after['prices']) == 2 and after['revision'] > body['revision']
    assert after['version'] != body['version']
    assert all(p['model'] == 'gpt-6-astra' for p in after['prices'])


@pytest.mark.parametrize('model,tool', [
    ('gemini-4-carbon', '*'), ('gemini-4-neon', '*'), ('gemini-4-hydrogen', '*'),
    ('gemini-4-neon-xhigh', 'Antigravity'), ('gemini-4-carbon-high', 'Antigravity'),
    ('gemini-4-hydrogen-xhigh', 'Antigravity'),
])
def test_gemini_verified_scopes(model, tool):
    from app.price_management import OfficialPriceImport
    data = payload(tool=tool, model=model, cache_write_per_million=None,
                   source_url='https://aistudio.google.com/docs/pricing')
    assert OfficialPriceImport(**data).model == model


@pytest.mark.parametrize('override', [
    {'model': 'gemini-4-hydrogen-tiered-high'}, {'model': 'gemini-4-carbon-xhigh'},
    {'model': 'gemini-4-neon-high-20261212'}, {'model': 'gemini-2.5-flash'},
    {'model': 'google/gemini-4-neon'}, {'model': 'gemini-4-neon'},
    {'tool': '*'}, {'tool': 'Cursor'}, {'cache_write_per_million': '0'},
    {'source_url': 'https://aistudio.google.com/docs/pricing//'},
    {'source_url': 'https://aistudio.google.com:0/docs/pricing'},
    {'source_url': 'https://AISTUDIO.google.com/docs/pricing'},
    {'source_url': 'https://aistudio.google.com/docs/models'},
    {'source_url': 'https://aistudio.google.com.example.org/docs/pricing'},
    {'source_url': 'https://developers.openai.com/api/docs/pricing'},
])
def test_gemini_unknown_tier_and_tool_rejected(override):
    from app.price_management import OfficialPriceImport
    from pydantic import ValidationError
    data = payload(tool='Antigravity', model='gemini-4-neon-high', cache_write_per_million=None,
                   source_url='https://aistudio.google.com/docs/pricing')
    with pytest.raises(ValidationError):
        OfficialPriceImport(**(data | override))


def test_gemini_opt_in_catalog_and_astra_price_backfill(harness):
    harness.app.state.settings = replace(harness.app.state.settings, public_org_slug='alpha')
    _, headers, _ = issue(harness)
    device = harness.enroll(admin_name='a_admin', user_name='a_member')
    report = harness.usage_payload()
    buckets = [('Antigravity', 'gemini-4-neon-high'), ('Other', 'gemini-4-neon-high'),
               ('Antigravity', 'gemini-4-hydrogen-tiered-high'), ('Codex', 'gpt-6.3-astra'),
               ('Codex', 'chatgpt/gpt-6.3-astra'),
               ('Antigravity', 'gemini-4-neon-high-20261212'),
               ('Antigravity', 'gemini-4-neon-high-2026-12-12'),
               ('Other', 'gemini-4-neon-low')]
    report['buckets'] = [dict(report['buckets'][0], tool=tool, model=model, input_tokens=1000000,
                              output_tokens=1000000, cache_read_tokens=1000000, cache_write_tokens=0)
                         for tool, model in buckets]
    assert harness.signed_post(device, report).status_code == 200
    for data in [
        payload(model='gpt-6.3-astra', input_per_million='8', output_per_million='40',
                cache_read_per_million='0.40', cache_write_per_million=None),
        payload(tool='Antigravity', model='gemini-4-neon-high', input_per_million='3', output_per_million='15',
                cache_read_per_million='0.15', cache_write_per_million=None,
                source_url='https://aistudio.google.com/docs/pricing')
    ]:
        for expected in (1, 0):
            r = harness.client.post('/api/v1/price-management/versions', headers=headers, json=data)
            assert r.status_code == 200, r.text
            assert r.json()['backfill']['changed_rows'] == expected
            catalog = harness.client.get('/api/v1/public/price-catalog?include_gemini=1')
            assert r.json()['catalog_version'] == catalog.json()['version']
    with harness.session_factory() as session:
        rows = session.scalars(select(DailyUsage).where(DailyUsage.device_id == device.id)).all()
        assert {(r.tool, r.model): r.cost_microunits for r in rows} == dict(
            zip(buckets, (18150000, None, None, 48400000, None, None, None, None)))
    # A different tool cannot establish the start date of an Antigravity price.
    absent = payload(tool='Antigravity', model='gemini-4-neon-low', cache_write_per_million=None,
                     source_url='https://aistudio.google.com/docs/pricing/')
    rejected = harness.client.post('/api/v1/price-management/versions', headers=headers, json=absent)
    assert rejected.status_code == 422 and 'first appearance' in rejected.text
    path = '/api/v1/public/price-catalog'
    legacy = harness.client.get(path)
    rich = harness.client.get(path + '?include_gemini=1', headers={'If-None-Match': legacy.headers['etag']})
    assert rich.status_code == 200 and rich.headers['etag'] != legacy.headers['etag']
    assert [p['model'] for p in legacy.json()['prices']] == ['gpt-6.3-astra']
    assert len(rich.json()['prices']) == 2
    assert rich.json()['revision'] == legacy.json()['revision']
    signed_path = '/api/v1/device/price-catalog'
    assert harness.signed_get(device, signed_path).json() == legacy.json()
    extended = signed_path + '/extended'
    assert harness.client.get(extended).status_code == 401
    assert harness.signed_get(device, extended).json() == rich.json()
    other = harness.enroll(admin_name='b_admin', user_name='b_member')
    assert harness.signed_get(other, extended).json()['prices'] == []
    assert harness.client.get(path + '?include_gemini=1',
                              headers={'If-None-Match': rich.headers['etag']}).status_code == 304
