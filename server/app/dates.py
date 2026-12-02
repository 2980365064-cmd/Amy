"""生日（公历/农历）下一次日期计算，以及重复待办的顺延。"""
import calendar
from datetime import date, datetime, timedelta

from lunar_python import Lunar, LunarYear, Solar

from . import config


def _lunar_to_solar(year: int, month: int, day: int, leap: bool) -> date:
    """农历 → 公历。当年没有这个闰月就用平月；没有三十就用廿九。"""
    leap_month = LunarYear.fromYear(year).getLeapMonth()
    m = -month if (leap and leap_month == month) else month
    for d in (day, day - 1):
        try:
            s = Lunar.fromYmd(year, m, d).getSolar()
            return date(s.getYear(), s.getMonth(), s.getDay())
        except Exception:  # noqa: BLE001  lunar_python 对不存在的日期抛普通异常
            continue
    raise ValueError(f"无效农历日期 {year}-{month}-{day}")


def _solar_in_year(year: int, month: int, day: int) -> date:
    # 2 月 29 日生日，平年按 2 月 28 日
    last = calendar.monthrange(year, month)[1]
    return date(year, month, min(day, last))


def next_birthday(b: dict, today: date | None = None) -> date:
    today = today or datetime.now(config.TZ).date()
    if b["calendar"] == "lunar":
        ly = Solar.fromYmd(today.year, today.month, today.day).getLunar().getYear()
        for y in (ly - 1, ly, ly + 1):
            d = _lunar_to_solar(y, b["month"], b["day"], bool(b["leap_month"]))
            if d >= today:
                return d
        raise ValueError("无法计算农历生日")
    d = _solar_in_year(today.year, b["month"], b["day"])
    return d if d >= today else _solar_in_year(today.year + 1, b["month"], b["day"])


def enrich_birthday(b: dict, today: date | None = None) -> dict:
    today = today or datetime.now(config.TZ).date()
    nxt = next_birthday(b, today)
    out = {**b, "next_date": nxt.isoformat(), "days_left": (nxt - today).days}
    if b.get("birth_year"):
        out["age"] = nxt.year - b["birth_year"]  # 农历按“过了第几个生日”近似
    if b["calendar"] == "lunar":
        lunar = Solar.fromYmd(nxt.year, nxt.month, nxt.day).getLunar()
        out["lunar_text"] = f"农历{lunar.getMonthInChinese()}月{lunar.getDayInChinese()}"
    return out


# ---------------------------------------------------------------- 重复待办

def _shift(ts: str | None, repeat: str) -> str | None:
    if not ts:
        return None
    t = datetime.fromisoformat(ts)
    if repeat == "daily":
        t += timedelta(days=1)
    elif repeat == "weekly":
        t += timedelta(weeks=1)
    elif repeat in ("monthly", "yearly"):
        y, m = (t.year, t.month + 1) if repeat == "monthly" else (t.year + 1, t.month)
        if m > 12:
            y, m = y + 1, 1
        t = t.replace(year=y, month=m, day=min(t.day, calendar.monthrange(y, m)[1]))
    return t.isoformat(timespec="seconds")


def roll_forward(todo: dict) -> dict:
    """完成一个重复待办：时间顺延到下一个不早于现在的周期。"""
    now = datetime.now(config.TZ)
    due, remind = todo.get("due_at"), todo.get("remind_at")
    for _ in range(1000):
        due, remind = _shift(due, todo["repeat"]), _shift(remind, todo["repeat"])
        anchor = due or remind
        if anchor is None or datetime.fromisoformat(anchor) > now:
            break
    return {"due_at": due, "remind_at": remind}
