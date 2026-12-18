"""Scheduled jobs: run code every few minutes, every day at a time, or once later.

    @bot.every(minutes=5)
    async def check_prices(): ...

    @bot.daily("08:30", tz="Asia/Karachi", days="mon-fri")
    async def morning(): await bot.send(CHANNEL, "Good morning! Today's levels: …")

    bot.later(60, remind, chat_id)   # once, in 60 seconds

Jobs run while the bot runs (``run()``, ``start_polling()``, ``run_webhook()``; with your own web framework
call ``bot.start_jobs()``). A failing job goes to the error handler and runs again next time.
"""
import asyncio
import datetime as dt
import inspect
import logging

log = logging.getLogger("hushavia")
_DAYS = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]


def parse_days(days):
    """"mon-fri", "sat,sun", ["mon", "wed"], [0, 2] → a set of weekday numbers (Monday = 0)."""
    if days is None:
        return set(range(7))
    if isinstance(days, str):
        out = set()
        for part in days.lower().replace(" ", "").split(","):
            if "-" in part:
                a, b = part.split("-", 1)
                i, j = _DAYS.index(a[:3]), _DAYS.index(b[:3])
                out |= set(range(i, j + 1)) if i <= j else set(range(i, 7)) | set(range(0, j + 1))
            elif part:
                out.add(_DAYS.index(part[:3]))
        return out
    return {d if isinstance(d, int) else _DAYS.index(str(d).lower()[:3]) for d in days}


def _zone(tz):
    if tz is None:
        return dt.timezone.utc
    if isinstance(tz, dt.tzinfo):
        return tz
    from zoneinfo import ZoneInfo  # Python 3.9+
    return ZoneInfo(tz)


def next_daily(now, hh, mm, zone, days):
    """The next time it is hh:mm in ``zone`` on one of ``days`` (an aware datetime), after ``now``."""
    local = now.astimezone(zone)
    for add in range(0, 8):
        day = (local + dt.timedelta(days=add)).date()
        if day.weekday() not in days:
            continue
        at = dt.datetime(day.year, day.month, day.day, hh, mm, tzinfo=zone)
        if at > local:
            return at
    raise ValueError("No day to run on")


class Job:
    def __init__(self, name, fn, args=()):
        self.name = name
        self.fn = fn
        self.args = args
        self.task = None

    def cancel(self):
        """Stops this job (it won't run again)."""
        if self.task:
            self.task.cancel()


class Scheduler:
    def __init__(self, on_error):
        self._plans = []  # (job, next_delay(now) -> seconds | None)
        self._on_error = on_error
        self._running = False

    def add(self, job, plan):
        self._plans.append((job, plan))
        if self._running:
            self._launch(job, plan)
        return job

    def start(self):
        if self._running:
            return
        self._running = True
        for job, plan in self._plans:
            self._launch(job, plan)

    def stop(self):
        self._running = False
        for job, _ in self._plans:
            job.cancel()

    def _launch(self, job, plan):
        job.task = asyncio.get_running_loop().create_task(self._loop(job, plan))

    async def _loop(self, job, plan):
        while True:
            delay = plan(dt.datetime.now(dt.timezone.utc))
            if delay is None:
                self._plans.remove((job, plan))
                return
            # long waits in short steps, so a changed clock (sleep, NTP) can't delay a daily job by hours
            end = asyncio.get_running_loop().time() + max(0.0, delay)
            while True:
                left = end - asyncio.get_running_loop().time()
                if left <= 0:
                    break
                await asyncio.sleep(min(left, 300))
                if left > 300 and getattr(plan, "replan", False):
                    fresh = plan(dt.datetime.now(dt.timezone.utc))
                    if fresh is not None:
                        end = asyncio.get_running_loop().time() + max(0.0, fresh)
            try:
                r = job.fn(*job.args)
                if inspect.isawaitable(r):
                    await r
            except asyncio.CancelledError:
                raise
            except Exception as e:  # noqa: BLE001 — a failing job runs again next time
                await self._on_error(e, {"kind": "job", "job": job.name})


def every_plan(seconds, first_now):
    state = {"first": True}

    def plan(now):
        if state["first"]:
            state["first"] = False
            if first_now:
                return 0
        return seconds
    return plan


def daily_plan(hh, mm, zone, days):
    def plan(now):
        return (next_daily(now, hh, mm, zone, days) - now).total_seconds()
    plan.replan = True
    return plan


def once_plan(delay):
    state = {"done": False}

    def plan(now):
        if state["done"]:
            return None
        state["done"] = True
        return max(0.0, delay)
    return plan
