"""Offline WorkingHours tools. No application launch or synchronization."""

import argparse
import json
import sqlite3
import subprocess
import sys
from pathlib import Path

from . import offline, store
from .engine import edit_copy, require, unique_json


def load_plan(path):
    with path.open("rb") as f:
        raw = f.read(2_000_001)
    require(len(raw) <= 2_000_000, "Plan too large")
    return json.loads(raw.decode("utf-8"), object_pairs_hook=unique_json)


def main(argv=None):
    p = argparse.ArgumentParser(prog="whctl", description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    snapshot = sub.add_parser(
        "snapshot", help="Back up the stopped app to a new file under ~/.workinghours-headless"
    )
    snapshot.add_argument("output", type=Path)
    inspect = sub.add_parser("inspect", help="Verify a snapshot and summarize or read activities")
    inspect.add_argument("source", type=Path)
    which = inspect.add_mutually_exclusive_group()
    which.add_argument("--id", type=int, help="Show a record and its tag guards")
    which.add_argument("--last", type=int, help="Show up to 1000 most recent records")
    inspect.add_argument("--catalog", action="store_true", help="Include project and tag names")
    plan = sub.add_parser("plan", help="Draft a description or details change as JSON")
    plan.add_argument("source", type=Path)
    plan.add_argument("--id", type=int, required=True)
    plan.add_argument("--description", help="New description; use - to read standard input")
    plan.add_argument("--details", help="New details; use - to read standard input")
    preview = sub.add_parser("preview", help="Test a plan on a new private copy")
    preview.add_argument("source", type=Path)
    preview.add_argument("output", type=Path)
    preview.add_argument("--plan", required=True, type=Path)
    apply = sub.add_parser(
        "apply", help="Commit an approved preview to the stopped macOS app database"
    )
    apply.add_argument("source", type=Path, help="Retained snapshot from before the edit")
    apply.add_argument("--plan", type=Path, required=True)
    apply.add_argument("--preview", type=Path, required=True)
    apply.add_argument("--approve", required=True, help="Reviewed plan_sha256 from preview")
    args = p.parse_args(argv)
    try:
        if args.command == "snapshot":
            result = store.backup(args.output)
        elif args.command == "inspect":
            result = store.inspect(args.source, args.id, args.last, args.catalog)
        elif args.command == "plan":
            if args.description == "-" or args.details == "-":
                require(args.description != args.details, "Only one field can read standard input")
                text = sys.stdin.read(65538).removesuffix("\n")
                if args.description == "-":
                    args.description = text
                else:
                    args.details = text
            result = store.draft(args.source, args.id, args.description, args.details)
        elif args.command == "apply":
            result = offline.apply_offline(
                offline.LIVE,
                args.source,
                load_plan(args.plan),
                approval=args.approve,
                preview=args.preview,
            )
        else:
            result = edit_copy(args.source, args.output, load_plan(args.plan))
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except (
        ValueError,
        OSError,
        sqlite3.Error,
        TypeError,
        KeyError,
        subprocess.SubprocessError,
        RecursionError,
    ) as exc:
        message = {"error": str(exc)}
        if args.command == "apply":
            message["warning"] = (
                "Read back the target before retrying; failure may be after commit."
            )
        print(json.dumps(message), file=sys.stderr)
        return 2
