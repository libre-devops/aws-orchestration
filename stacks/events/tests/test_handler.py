"""The function with events made up on this machine: no AWS account, no network. Run it with:

    python3 -m unittest discover -s stacks/events/tests -p 'test_*.py'
"""

import contextlib
import importlib.util
import io
import json
import pathlib
import unittest

FILES = pathlib.Path(__file__).resolve().parent.parent / "files"

spec = importlib.util.spec_from_file_location("handler", FILES / "handler.py")
function = importlib.util.module_from_spec(spec)
spec.loader.exec_module(function)

# The shape of an event that S3 sends to EventBridge.
OBJECT_CREATED = {
    "version": "0",
    "id": "17793124-05d4-b198-2fde-7ededc63b103",
    "detail-type": "Object Created",
    "source": "aws.s3",
    "account": "111122223333",
    "time": "2026-12-31T00:00:00Z",
    "region": "eu-west-2",
    "resources": ["arn:aws:s3:::s3-ldo-euw2-tst-evt-000000"],
    "detail": {
        "version": "0",
        "bucket": {"name": "s3-ldo-euw2-tst-evt-000000"},
        "object": {"key": "incoming/a file.txt", "size": 5, "sequencer": "617f08299329d189"},
        "requester": "111122223333",
        "reason": "PutObject",
    },
}


def written(event):
    """What the function writes to its log for an event."""
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        function.handler(event, None)
    return output.getvalue()


class HandlerTest(unittest.TestCase):
    def test_an_object_is_one_line_with_its_bucket_and_key(self):
        lines = written(OBJECT_CREATED).splitlines()
        self.assertEqual(len(lines), 1)
        self.assertEqual(
            json.loads(lines[0]),
            {"source": "aws.s3", "detail-type": "Object Created", "bucket": "s3-ldo-euw2-tst-evt-000000", "key": "incoming/a file.txt"},
        )

    def test_the_account_number_is_not_written(self):
        self.assertNotIn("111122223333", written(OBJECT_CREATED))

    def test_a_key_with_a_line_break_is_still_one_line(self):
        event = {**OBJECT_CREATED, "detail": {"bucket": {"name": "b"}, "object": {"key": "incoming/a\nb"}}}
        lines = written(event).splitlines()
        self.assertEqual(len(lines), 1)
        self.assertEqual(json.loads(lines[0])["key"], "incoming/a\nb")

    def test_another_event_has_no_bucket_and_no_key(self):
        event = {"source": "aws.events", "detail-type": "Scheduled Event", "account": "111122223333", "detail": {}}
        self.assertEqual(json.loads(written(event)), {"source": "aws.events", "detail-type": "Scheduled Event"})

    def test_an_event_with_nothing_in_it_is_written_down_too(self):
        self.assertEqual(json.loads(written({})), {"source": None, "detail-type": None})


if __name__ == "__main__":
    unittest.main()
