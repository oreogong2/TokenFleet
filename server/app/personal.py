"""Private, device-authenticated summaries. No device keys or raw rows leave this module."""
from collections import Counter
from datetime import date, datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from pydantic import BaseModel
from sqlalchemy import select
from sqlalchemy.orm import Session

from .models import DailyUsage, Device, Organization, User, utcnow
from .security import DevicePrincipal
from .public_projection import _PUBLIC_MODEL


class DeviceSummary(BaseModel):
    label: str
    current: bool
    active: bool
    last_upload: str | None
    today: str
    last30: str
    year: str


class Month(BaseModel):
    month: int
    current: str | None
    previous: str | None


class PersonalOverview(BaseModel):
    through: str
    first_day: str | None
    devices: list[DeviceSummary]
    week: str
    prior_week: str
    daily_average: str
    active_days: int
    cache_tenths: int | None
    fastest_model: str | None
    gain: str
    year: str
    prior_year: str
    months: list[Month]


def has_report(session: Session, org: Organization, user: User) -> bool:
    # Both the current and previous calendar year's report are shareable.
    today = utcnow().astimezone(ZoneInfo(org.default_timezone)).date()
    return session.scalar(select(DailyUsage.id).where(
        DailyUsage.org_id == org.id, DailyUsage.user_id == user.id,
        DailyUsage.completeness == "exact", DailyUsage.is_deleted.is_(False),
        DailyUsage.usage_date.between(date(today.year - 1, 1, 1), today),
        (DailyUsage.input_tokens > 0) | (DailyUsage.output_tokens > 0) |
        (DailyUsage.cache_read_tokens > 0) | (DailyUsage.cache_write_tokens > 0),
    ).limit(1)) is not None


def _utc_string(value: datetime | None) -> str | None:
    if value is None:
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def overview(session: Session, principal: DevicePrincipal, limit: int, *, now=None) -> PersonalOverview:
    user, device = principal.user, principal.device
    if device.org_id != user.org_id or device.user_id != user.id or not device.is_active or not user.is_active:
        raise HTTPException(403, "personal summary unavailable")
    org = session.get(Organization, user.org_id)
    today = (now or utcnow()).astimezone(ZoneInfo(org.default_timezone)).date()
    first = date(today.year - 1, 1, 1)
    month_start = today - timedelta(days=29)
    monday = today - timedelta(days=today.weekday())
    devices = session.scalars(select(Device).where(
        Device.org_id == org.id, Device.user_id == user.id
    ).order_by(Device.created_at, Device.id).limit(1001)).all()
    if len(devices) > 1000:
        raise HTTPException(422, "device summary exceeds limit")
    usage = select(DailyUsage.device_id, DailyUsage.usage_date, _PUBLIC_MODEL,
                   DailyUsage.input_tokens, DailyUsage.output_tokens,
                   DailyUsage.cache_read_tokens, DailyUsage.cache_write_tokens).where(
        DailyUsage.org_id == org.id, DailyUsage.user_id == user.id,
        DailyUsage.completeness == "exact", DailyUsage.is_deleted.is_(False),
        DailyUsage.usage_date.between(first, today),
        (DailyUsage.input_tokens > 0) | (DailyUsage.output_tokens > 0) |
        (DailyUsage.cache_read_tokens > 0) | (DailyUsage.cache_write_tokens > 0))
    # Sum in Python integers: exact totals can exceed BIGINT across devices.
    daily, recent, ytd, months, growth = (Counter() for _ in range(5))
    active = set()
    earliest = None
    week = prior_week = cache = 0
    for index, (key, day, model, inp, out, read, write) in enumerate(
            session.execute(usage.limit(limit + 1)).yield_per(1000)):
        if index >= limit:
            raise HTTPException(422, "personal summary exceeds scan limit")
        amount = inp + out + read + write
        if not amount:
            continue
        earliest = min(earliest or day, day)
        months[day.year, day.month] += amount
        if day.year == today.year:
            ytd[key] += amount
        if day == today:
            daily[key] += amount
        if day >= month_start:
            recent[key] += amount
            active.add(day)
            cache += read + write
        if day >= monday:
            week += amount
            growth[model] += amount
        elif monday - timedelta(days=7) <= day <= today - timedelta(days=7):
            prior_week += amount
            growth[model] -= amount
    counts = Counter()
    summaries = []
    for item in devices:
        platform = {"macos": "Mac", "windows": "Windows"}.get(item.platform.lower(), "Device")
        counts[platform] += 1
        summaries.append(DeviceSummary(
            label=f"{platform} {counts[platform]}", current=item.id == device.id,
            active=item.is_active, last_upload=_utc_string(item.last_successful_sync_at),
            today=str(daily[item.id]), last30=str(recent[item.id]), year=str(ytd[item.id])))
    top = min((model for model in growth if growth[model] > 0 and model.lower() != "unknown"),
              key=lambda model: (-growth[model], model), default=None)
    total = sum(recent.values())
    return PersonalOverview(
        through=today.isoformat(), first_day=earliest.isoformat() if earliest else None,
        devices=summaries, week=str(week), prior_week=str(prior_week),
        daily_average=str((total + 15) // 30), active_days=len(active),
        cache_tenths=(cache * 1000 // total if total else None),
        fastest_model=top, gain=str(growth[top] if top else 0), year=str(sum(ytd.values())),
        prior_year=str(sum(n for (y, _), n in months.items() if y < today.year)),
        months=[Month(month=m, current=str(months[today.year, m]) if (today.year,m) in months else None,
                      previous=str(months[today.year-1, m]) if (today.year-1,m) in months else None)
                for m in range(1, 13)])
