"""Writes one line of JSON for each event that an EventBridge rule hands it.

The line says what the event is: its source and type and, for an event of S3, the bucket and the key.
The rest of the event is left out, because it holds the account number. Standard library only.
"""

import json


def handler(event, context):
    line = {"source": event.get("source"), "detail-type": event.get("detail-type")}

    if line["source"] == "aws.s3":
        detail = event.get("detail") or {}
        line["bucket"] = (detail.get("bucket") or {}).get("name")
        line["key"] = (detail.get("object") or {}).get("key")

    print(json.dumps(line))
    return line
