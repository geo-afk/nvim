--- increment/civil.lua
--- Integer calendar and clock arithmetic, with no dependency on `os.time`,
--- `os.date`, or a C library's idea of a timezone.
---
--- Stepping a date needs one thing: a bijection between a calendar date and
--- an integer day number, so "a day later" is `+ 1` and every month-length
--- and leap-year question answers itself. That bijection is Howard
--- Hinnant's `days_from_civil` / `civil_from_days` pair — branch-free
--- integer arithmetic over a 400-year Gregorian era (146097 days, exactly),
--- correct for any year, not just the range a 32-bit `time_t` covers.
---
--- Dates here are plain tables: `{ year, month, day }`, month and day
--- 1-based. Times are `{ hour, min, sec }`. Nothing is mutated; every
--- function returns a new table.
local M = {}

--- Days in one 400-year Gregorian era: 400*365 + 97 leap days.
M.ERA_DAYS = 146097

--- Days from 0000-03-01 (the era's natural origin) to 1970-01-01, the shift
--- that makes the epoch day zero.
local EPOCH_SHIFT = 719468

local MONTH_LENGTHS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

--- Floor division, which is what every step below means by `/`. Lua's `//`
--- exists in 5.3+ but LuaJIT is 5.1: `math.floor` is the portable spelling.
--- @param a number
--- @param b number
--- @return number
local function div(a, b)
  return math.floor(a / b)
end

--- The Gregorian leap rule, in the order it is actually decided: every
--- fourth year, except centuries, except every fourth century.
--- @param year number
--- @return boolean
function M.is_leap(year)
  return year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
end

--- How many days a given month has.
--- @param year number
--- @param month number  1-12
--- @return number
function M.month_days(year, month)
  if month == 2 and M.is_leap(year) then return 29 end
  return MONTH_LENGTHS[month] or 30
end

--- The day number for a calendar date: 0 for 1970-01-01, negative before it.
---
--- The trick is to start the year in March, which pushes the leap day to the
--- end of the year where it stops perturbing every following month. `153`
--- and `5` encode the March-to-February month-length pattern (31 30 31 30 31
--- 31 30 31 30 31 31 28) as one linear expression.
--- @param year number
--- @param month number
--- @param day number
--- @return number
function M.to_days(year, month, day)
  local y = year - (month <= 2 and 1 or 0)
  -- Floored already: C's `y >= 0 ? y : y - 399` corrects a division that
  -- truncates, and applied again here it put every date before 400 BC a
  -- day out.
  local era = div(y, 400)
  local year_of_era = y - era * 400
  local day_of_year = div(153 * (month + (month > 2 and -3 or 9)) + 2, 5) + day - 1
  local day_of_era = year_of_era * 365
    + div(year_of_era, 4)
    - div(year_of_era, 100)
    + day_of_year
  return era * M.ERA_DAYS + day_of_era - EPOCH_SHIFT
end

--- The calendar date for a day number: the exact inverse of `to_days`.
--- @param days number
--- @return {year:number, month:number, day:number}
function M.from_days(days)
  local z = days + EPOCH_SHIFT
  local era = div(z, M.ERA_DAYS)
  local day_of_era = z - era * M.ERA_DAYS
  local year_of_era = div(
    day_of_era - div(day_of_era, 1460) + div(day_of_era, 36524) - div(day_of_era, 146096),
    365)
  local year = year_of_era + era * 400
  local day_of_year = day_of_era - (365 * year_of_era + div(year_of_era, 4) - div(year_of_era, 100))
  local shifted_month = div(5 * day_of_year + 2, 153)
  local day = day_of_year - div(153 * shifted_month + 2, 5) + 1
  local month = shifted_month + (shifted_month < 10 and 3 or -9)
  return { year = year + (month <= 2 and 1 or 0), month = month, day = day }
end

--- A date `delta` days later (or earlier).
--- @param date {year:number, month:number, day:number}
--- @param delta number
--- @return {year:number, month:number, day:number}
function M.add_days(date, delta)
  return M.from_days(M.to_days(date.year, date.month, date.day) + delta)
end

--- A date `delta` months later, keeping the day of the month where the
--- target month has one. January 31st plus a month is February 28th, not
--- March 3rd: "next month" means the same date next month, and the last day
--- of a short month is the closest thing to a 31st that exists.
--- @param date {year:number, month:number, day:number}
--- @param delta number
--- @return {year:number, month:number, day:number}
function M.add_months(date, delta)
  local months = (date.year * 12 + (date.month - 1)) + delta
  local year, month = div(months, 12), months % 12 + 1
  return { year = year, month = month, day = math.min(date.day, M.month_days(year, month)) }
end

--- A date `delta` years later, clamping February 29th in a year that has no
--- such day.
--- @param date {year:number, month:number, day:number}
--- @param delta number
--- @return {year:number, month:number, day:number}
function M.add_years(date, delta)
  local year = date.year + delta
  return { year = year, month = date.month, day = math.min(date.day, M.month_days(year, date.month)) }
end

--- A time `delta` seconds later, wrapping within the day. Adding a minute to
--- 12:59 gives 13:00 — a clock carries, it does not saturate.
--- @param time {hour:number, min:number, sec:number}
--- @param delta number
--- @return {hour:number, min:number, sec:number}
function M.add_seconds(time, delta)
  local total = ((time.hour * 3600 + time.min * 60 + (time.sec or 0)) + delta) % 86400
  return {
    hour = div(total, 3600),
    min = div(total % 3600, 60),
    sec = total % 60,
  }
end

--- True when `{year, month, day}` names a day that exists.
--- @param year number
--- @param month number
--- @param day number
--- @return boolean
function M.is_valid_date(year, month, day)
  if month < 1 or month > 12 then return false end
  return day >= 1 and day <= M.month_days(year, month)
end

--- True when `{hour, min, sec}` names a time that exists.
--- @param hour number
--- @param min number
--- @param sec number|nil
--- @return boolean
function M.is_valid_time(hour, min, sec)
  return hour >= 0 and hour <= 23
    and min >= 0 and min <= 59
    and (sec == nil or (sec >= 0 and sec <= 59))
end

return M
