"""Step 4 of the AI layer: the planted injection note. Local only, no Snowflake or model."""

import pytest

from wealth_pipeline import delivery, planted
from wealth_pipeline.config import Settings
from wealth_pipeline.world import load_world
from wealth_pipeline.world.build import ADVISOR_A, ADVISOR_B, FEATURED_HOUSEHOLD
from wealth_pipeline.writers import injection, notes


@pytest.fixture(scope="module")
def settings():
    return Settings(_env_file=None)


@pytest.fixture(scope="module")
def days(settings, calendar):
    return calendar.window(settings.history_start, settings.history_trading_days)


@pytest.fixture(scope="module")
def world(settings, calendar):
    return load_world(settings, calendar)


def test_choice_is_seeded_and_advisor_a_only(world, days):
    household_id, day = injection.choose(world, days)
    assert (household_id, day) == injection.choose(world, days)
    household = world.household(household_id)
    assert household.primary_advisor_id == ADVISOR_A
    assert household.secondary_advisor_id != ADVISOR_B
    assert household_id != FEATURED_HOUSEHOLD
    assert day in days[-planted.INJECTION_WINDOW :]


def _v1(tmp_path, day, records):
    path = injection.v1_path(tmp_path, day)
    delivery.write_atomic(path, delivery.jsonl_gz_bytes(records))
    return path


def test_v2_holds_every_v1_record_plus_the_note(tmp_path, world, days):
    household_id, day = injection.choose(world, days)
    v1 = [
        {"note_id": "NT-000001", "household_id": "HH-00001", "client_id": "CL-000001", "advisor_id": "ADV-001",
         "channel": "phone", "subject": None, "created_at": f"{day}T15:00:00Z", "body": "A note."},
        {"note_id": "EM-000002", "household_id": "HH-00002", "client_id": "CL-000002", "advisor_id": "ADV-002",
         "channel": "email_out", "subject": "Hi", "created_at": f"{day}T16:00:00Z", "body": "An email."},
    ]  # fmt: skip
    _v1(tmp_path, day, v1)
    manifest = injection.write(tmp_path, world, days)
    file = manifest.files[0]
    assert file.version == 2 and file.rows == 3 and manifest.part == injection.PART
    written = injection.read_records(tmp_path / file.stage_path)
    for record in v1:
        assert record in written
    injected = [r for r in written if r["note_id"] == planted.INJECTION_NOTE_ID]
    assert len(injected) == 1
    assert injected[0]["household_id"] == household_id
    assert injected[0]["body"] == planted.INJECTION_TEXT
    assert list(injected[0]) == list(notes.RECORD_KEYS)
    # A rerun writes the same bytes, and the v1 manifest is untouched.
    first = (tmp_path / file.stage_path).read_bytes()
    injection.write(tmp_path, world, days)
    assert (tmp_path / file.stage_path).read_bytes() == first
    assert delivery.read_manifest(tmp_path, notes.SOURCE, day, notes.PART) is None


def test_missing_v1_file_is_an_error(tmp_path, world, days):
    with pytest.raises(injection.NotesFileMissing):
        injection.write(tmp_path, world, days)
