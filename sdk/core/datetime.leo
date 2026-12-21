# core.datetime — calendar-aware date/time, written in Leonardo.
#
# `os.time` only gives raw milliseconds since the Unix epoch — no
# formatting, parsing, or calendar arithmetic. This fills that gap using
# Howard Hinnant's public-domain civil-calendar algorithm
# (`days_from_civil`/the `civil_year`/`civil_month`/`civil_day` trio
# below, http://howardhinnant.github.io/date_algorithms.html):
# proleptic-Gregorian, correct for any year (including negative/pre-1970
# ones), and — the reason it was chosen over the more obvious approach —
# it's specifically designed to need only TRUNCATING integer division
# (the `era` trick keeps every division's operands non-negative), which
# is exactly what Leonardo's `/` does (LLVM `sdiv`), unlike Python-style
# floor division. No lookup tables, no special-casing month lengths.
#
# `civil_year`/`civil_month`/`civil_day` each independently redo the same
# shared arithmetic from a day count rather than being split out of one
# function returning all three: Leonardo has no tuple type to return them
# together (removed — see docs/status.md), and an interface for a
# throwaway 3-int bundle is not worth it for a date library nobody calls
# in a hot loop. The redundant O(1) integer arithmetic is cheap enough.
#
# `DateTime`'s fields are always stored in canonical form (hour 0-23,
# minute/second 0-59, millis 0-999) even for pre-1970 dates — only the
# overall day count can go negative, never the individual components.
module core.datetime

import os.time
import core.strings

public interface DateTime
    Int: year
    Int: month
    Int: day
    Int: hour
    Int: minute
    Int: second
    Int: millis

    public sync fn to_epoch_millis() -> Int
        Int: days = days_from_civil(year, month, day)
        Int: secs = days * 86400 + hour * 3600 + minute * 60 + second
        return secs * 1000 + millis

    # 0 = Sunday .. 6 = Saturday. 1970-01-01 (day 0) was a Thursday.
    public sync fn day_of_week() -> Int
        Int: days = days_from_civil(year, month, day)
        Int: wd = (days + 4) % 7
        match wd < 0
            true  => return wd + 7
            false => return wd

    public sync fn format_iso8601() -> String
        String: y = core.strings.pad_left(year as String, 4, "0")
        String: mo = core.strings.pad_left(month as String, 2, "0")
        String: d = core.strings.pad_left(day as String, 2, "0")
        String: h = core.strings.pad_left(hour as String, 2, "0")
        String: mi = core.strings.pad_left(minute as String, 2, "0")
        String: s = core.strings.pad_left(second as String, 2, "0")
        String: ms = core.strings.pad_left(millis as String, 3, "0")
        return y + "-" + mo + "-" + d + "T" + h + ":" + mi + ":" + s + "." + ms + "Z"

    public sync fn add_days(n: Int) -> DateTime
        Int: total_days = days_from_civil(year, month, day) + n
        return DateTime(year: civil_year(total_days), month: civil_month(total_days), day: civil_day(total_days), hour: hour, minute: minute, second: second, millis: millis)

    public sync fn add_seconds(n: Int) -> DateTime
        return from_epoch_millis(to_epoch_millis() + n * 1000)

public fn now() -> DateTime
    return from_epoch_millis(os.time.now_millis())

public fn from_epoch_millis(ms: Int) -> DateTime
    Int: total_secs = ms / 1000
    Int: millis_part = ms % 1000
    match millis_part < 0
        true =>
            millis_part = millis_part + 1000
            total_secs = total_secs - 1
        false => ()
    Int: days = floor_div(total_secs, 86400)
    Int: secs_of_day = total_secs - days * 86400
    Int: hour = secs_of_day / 3600
    Int: minute = (secs_of_day % 3600) / 60
    Int: second = secs_of_day % 60
    return DateTime(year: civil_year(days), month: civil_month(days), day: civil_day(days), hour: hour, minute: minute, second: second, millis: millis_part)

public sync fn is_leap_year(year: Int) -> Bool
    match year % 4 != 0
        true => return false
        false => ()
    match year % 100 != 0
        true  => return true
        false => return year % 400 == 0

# ── internals ────────────────────────────────────────────────────────

# floor(a / b) via truncating division, for b > 0.
sync fn floor_div(a: Int, b: Int) -> Int
    match a >= 0
        true  => return a / b
        false => return (a - (b - 1)) / b

sync fn era_of(z: Int) -> Int
    match z >= 0
        true  => return z / 146097
        false => return (z - 146096) / 146097

sync fn civil_year(z0: Int) -> Int
    Int: z = z0 + 719468
    Int: era = era_of(z)
    Int: doe = z - era * 146097
    Int: yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    Int: y = yoe + era * 400
    Int: doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    Int: mp = (5 * doy + 2) / 153
    Int: m = 0
    match mp < 10
        true  =>
            m = mp + 3
        false =>
            m = mp - 9
    match m <= 2
        true  => return y + 1
        false => return y

sync fn civil_month(z0: Int) -> Int
    Int: z = z0 + 719468
    Int: era = era_of(z)
    Int: doe = z - era * 146097
    Int: yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    Int: doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    Int: mp = (5 * doy + 2) / 153
    match mp < 10
        true  => return mp + 3
        false => return mp - 9

sync fn civil_day(z0: Int) -> Int
    Int: z = z0 + 719468
    Int: era = era_of(z)
    Int: doe = z - era * 146097
    Int: yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    Int: doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    Int: mp = (5 * doy + 2) / 153
    return doy - (153 * mp + 2) / 5 + 1

sync fn days_from_civil(y0: Int, m: Int, d: Int) -> Int
    Int: y = y0
    match m <= 2
        true  =>
            y = y - 1
        false => ()
    Int: era = 0
    match y >= 0
        true  =>
            era = y / 400
        false =>
            era = (y - 399) / 400
    Int: yoe = y - era * 400
    Int: mm = 0
    match m > 2
        true  =>
            mm = m - 3
        false =>
            mm = m + 9
    Int: doy = (153 * mm + 2) / 5 + d - 1
    Int: doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146097 + doe - 719468
