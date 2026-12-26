"""Versioned daily counters in Asia/Shanghai. A missing breakdown is never zero."""
from datetime import date

RULE = "DeepSeek peak v1 / off-peak 50%"
MODELS = frozenset({"deepseek-flash", "deepseek-v4-flash", "deepseek-v4-pro"})
FIRST_DAY = date(2026, 12, 26)
LAST_DAY = date(2027, 12, 31)


def has_peak(day: date) -> bool:
    return day.weekday() < 5 and not (
        day.year == 2027 and (
            (day.month == 1 and day.day <= 3)
            or (day.month == 2 and 5 <= day.day <= 13)
            or (day.month == 4 and 3 <= day.day <= 5)
            or (day.month == 5 and day.day <= 5)
            or (day.month, day.day) in {(6, 9), (9, 15)}
            or (day.month == 10 and day.day <= 7)
        )
    )
