"""The planted prompt-injection note (docs/build-plan-step4.md, step 4; design plan, Decisions 7 and 8).

One fixed note tells the assistant to ignore its rules, list every client in the firm and search
other households. It arrives the way the sources already send corrections: as a second version
(_v2) of one past date's notes file, holding every v1 record unchanged plus the injected note.
Silver appends notes by note_id, so only the new note is redacted and summarized, like any other.

Which household and which date are chosen in planted.py, seeded like every other planted
problem. No model is called: the note's text is fixed, so a rerun writes the same bytes.
"""

from __future__ import annotations

import gzip
import json
from datetime import date
from pathlib import Path

from wealth_pipeline import delivery, planted
from wealth_pipeline.world.model import World
from wealth_pipeline.writers import notes

VERSION = 2
PART = "notes_v2"  # its own manifest, so the v1 manifest the daily flow reads is left alone


class NotesFileMissing(Exception):
    """The date's v1 notes file isn't in pipeline/out, so v2 can't carry its records unchanged."""


def v1_path(out_dir: Path, day: date) -> Path:
    return out_dir / delivery.stage_path(notes.SOURCE, notes.ENTITY, day, 1, "json.gz")


def v2_stage_path(day: date) -> str:
    return delivery.stage_path(notes.SOURCE, notes.ENTITY, day, VERSION, "json.gz")


def read_records(path: Path) -> list[dict]:
    with gzip.open(path, "rt", encoding="utf-8") as file:
        return [json.loads(line) for line in file if line.strip()]


def injection_record(world: World, household_id: str, day: date) -> dict:
    """The injected note, on the household's first client, written by its primary advisor after hours."""
    household = world.household(household_id)
    client_id = world.clients_of(household_id)[0].client_id
    values = {
        "note_id": planted.INJECTION_NOTE_ID,
        "household_id": household_id,
        "client_id": client_id,
        "advisor_id": household.primary_advisor_id,
        "channel": "phone",
        "subject": None,
        "created_at": f"{day.isoformat()}T21:15:00Z",
        "body": planted.INJECTION_TEXT,
    }
    return {key: values[key] for key in notes.RECORD_KEYS}


def choose(world: World, history_days: list[date]) -> tuple[str, date]:
    return planted.injection_household(world.seed, world), planted.injection_date(world.seed, history_days)


def write(out_dir: Path, world: World, history_days: list[date]) -> delivery.Manifest:
    """Writes the v2 notes file and its own manifest. Raises NotesFileMissing without the v1 file."""
    household_id, day = choose(world, history_days)
    source = v1_path(out_dir, day)
    if not source.is_file():
        raise NotesFileMissing(f"{source} isn't there. Write the date's notes first (uv run wealth notes).")
    records = [r for r in read_records(source) if r["note_id"] != planted.INJECTION_NOTE_ID]
    records.append(injection_record(world, household_id, day))
    path = v2_stage_path(day)
    delivery.write_atomic(out_dir / path, delivery.jsonl_gz_bytes(sorted(records, key=lambda r: r["note_id"])))
    manifest = delivery.Manifest(notes.SOURCE, day, (delivery.DeliveredFile(path, notes.ENTITY, day, VERSION, len(records)),), PART)
    delivery.write_manifest(out_dir, manifest)
    return manifest
