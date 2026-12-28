"""Decides whether gold has to be rebuilt. Not a DAG file itself.

A gold run keeps the Spark cluster busy for a good while, so it starts at most
every two hours (GOLD_EVERY), and only when it would change something:

  - silver holds changes that the last gold build has not read, or
  - a new day has begun since that build (a few models depend on the date).

Three small files on the volume that Airflow and the SQL endpoint share say
where things stand:

  silver_<source>_<method>.json  written by spark/jobs/build_silver.py: when it
                                 last read every table, and when it last
                                 changed one
  gold.json                      when the last successful gold build was asked for
  gold_requested.json            when gold was last asked for

A missing file means "not yet", so losing the volume costs one rebuild and
never leaves gold behind.
"""

from __future__ import annotations

import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path

STATE = Path(os.environ.get("REFRESH_STATE", "/opt/platform/state/checkpoints/refresh"))
# The day changes at midnight in Jakarta, Bangkok and Ho Chi Minh City (UTC+7).
# It is the last of the six markets to get there, so every market's day is over.
DAY_CHANGES = timezone(timedelta(hours=7))
# How often gold is built while data keeps changing. The hourly batch loads decide,
# and they never finish at quite the same minute, so a build may be half an hour early.
# Without that, a load finishing a minute sooner than the last would skip its turn.
GOLD_EVERY = timedelta(hours=2)
MAY_BE_EARLY = timedelta(minutes=30)


def _read(name: str) -> dict:
    try:
        return json.loads((STATE / f"{name}.json").read_text())
    except FileNotFoundError:
        return {}


def _moment(state: dict, key: str) -> datetime | None:
    return datetime.fromisoformat(state[key]) if state.get(key) else None


def _write(name: str, state: dict) -> None:
    STATE.mkdir(parents=True, exist_ok=True)
    draft = STATE / f"{name}.json.tmp"
    draft.write_text(json.dumps(state))
    draft.replace(STATE / f"{name}.json")


def gold_is_due(source: str, methods: list[str], method: str, now: datetime | None = None) -> tuple[bool, str]:
    """Whether to rebuild gold after `method` has refreshed the silver tables of `source`.

    Returns the answer and the reason, for the task's log. Gold keeps the
    rhythm of the batch loads: change data capture runs more often and leaves
    its changes for the next batch load to announce. Only the very first gold
    build starts as soon as all of silver is there, whichever load is last.
    """
    now = now or datetime.now(timezone.utc)
    silver = {name: _read(f"silver_{source}_{name}") for name in methods}
    waiting = [name for name, state in silver.items() if not state.get("loaded_at")]
    if waiting:
        return False, f"the first {' and '.join(waiting)} load of silver is not complete"

    sets_the_pace = method == ("batch" if "batch" in methods else methods[0])
    built_from = _moment(_read("gold"), "built_from")
    if built_from is None:
        if sets_the_pace or not _read("gold_requested"):
            return True, "gold has not been built yet"
        return False, "the first gold build has been asked for already"
    if not sets_the_pace:
        return False, "the next batch load decides whether gold is rebuilt"

    # Counted from the last build that succeeded: after a failed one, the next load asks again.
    if now - built_from < GOLD_EVERY - MAY_BE_EARLY:
        return False, f"gold is built every {GOLD_EVERY.total_seconds() / 3600:g} hours and was last built from {built_from:%Y-%m-%d %H:%M} UTC"

    changed = [name for name, state in silver.items() if (_moment(state, "changed_at") or built_from) > built_from]
    if changed:
        return True, f"silver has new {' and '.join(changed)} changes since the build of {built_from:%Y-%m-%d %H:%M} UTC"
    if now.astimezone(DAY_CHANGES).date() > built_from.astimezone(DAY_CHANGES).date():
        return True, f"a new day has begun since the build of {built_from:%Y-%m-%d %H:%M} UTC"
    return False, f"nothing in silver has changed since the build of {built_from:%Y-%m-%d %H:%M} UTC"


def record_gold_requested(now: datetime | None = None) -> None:
    _write("gold_requested", {"requested_at": (now or datetime.now(timezone.utc)).isoformat()})


def record_gold_built(asked_for: datetime) -> None:
    """Call when every gold model is built, with the time the run was asked for:
    anything that reached silver after that moment may have been missed."""
    _write("gold", {"built_from": asked_for.astimezone(timezone.utc).isoformat()})
