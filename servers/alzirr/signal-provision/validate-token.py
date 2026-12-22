import json
import re
import sys


def reject_constant(_value):
    raise ValueError("Invalid JSON constant")


def unique_object(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("Duplicate JSON key")
    return obj


try:
    response = json.load(sys.stdin, object_pairs_hook=unique_object, parse_constant=reject_constant)
    data = response["data"]["data"]
    token = data["token"]
    if set(data) != {"token"} or not re.fullmatch(r"[0-9a-f]{64}", token):
        raise ValueError("Invalid token record")
except (KeyError, TypeError, ValueError):
    sys.exit(1)
print(token)
