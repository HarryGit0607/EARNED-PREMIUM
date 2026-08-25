#!/usr/bin/env python3
"""Connect to the Premia Oracle database and report what came back.

Run with no arguments for a connectivity smoke test, or pass --sql to execute a
statement. Settings come from the environment so no credential is stored in the
repository:

    PREMIA_DB_HOST      default 10.0.0.18
    PREMIA_DB_PORT      default 1532
    PREMIA_DB_SID       default premia
    PREMIA_DB_USER      default P10_DEMO
    PREMIA_DB_PASSWORD  required, no default

Example:

    export PREMIA_DB_PASSWORD='...'
    python3 scripts/db_connect.py
    python3 scripts/db_connect.py --sql "select count(*) from pgim_product"
"""

from __future__ import annotations

import argparse
import os
import sys
import time

try:
    import oracledb
except ImportError:
    sys.exit("oracledb is not installed. Run: pip install -r requirements.txt")


DEFAULTS = {
    "host": "10.0.0.18",
    "port": "1532",
    "sid": "premia",
    "user": "P10_DEMO",
}

# Oracle and driver errors that have a specific, actionable cause. Anything not
# listed here is reported as-is.
DIAGNOSES = {
    "DPY-6005": (
        "The listener could not be reached at all. The host or port is wrong, a "
        "firewall is dropping the connection, or you are not on a network with a "
        "route to the database."
    ),
    "ORA-12505": (
        "The listener answered but does not know this SID. Check the SID spelling, "
        "or use a service name instead (--service-name)."
    ),
    "ORA-12514": (
        "The listener answered but does not know this service name. Check the "
        "spelling, or use a SID instead (--sid)."
    ),
    "ORA-01017": "The listener and database are fine, but the username or password is wrong.",
    "ORA-28000": "The account is locked. A DBA needs to unlock it.",
    "ORA-28001": "The password has expired and must be reset before this account can connect.",
}


def build_dsn(args: argparse.Namespace) -> str:
    if args.service_name:
        return oracledb.makedsn(args.host, args.port, service_name=args.service_name)
    return oracledb.makedsn(args.host, args.port, sid=args.sid)


def diagnose(message: str) -> str | None:
    for code, explanation in DIAGNOSES.items():
        if code in message:
            return explanation
    return None


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default=os.environ.get("PREMIA_DB_HOST", DEFAULTS["host"]))
    parser.add_argument("--port", type=int, default=int(os.environ.get("PREMIA_DB_PORT", DEFAULTS["port"])))
    parser.add_argument("--sid", default=os.environ.get("PREMIA_DB_SID", DEFAULTS["sid"]))
    parser.add_argument(
        "--service-name",
        default=os.environ.get("PREMIA_DB_SERVICE_NAME"),
        help="use a service name instead of a SID",
    )
    parser.add_argument("--user", default=os.environ.get("PREMIA_DB_USER", DEFAULTS["user"]))
    parser.add_argument("--sql", help="statement to execute instead of the smoke-test query")
    parser.add_argument("--timeout", type=int, default=30, help="TCP connect timeout in seconds")
    parser.add_argument("--rows", type=int, default=20, help="maximum rows to print for --sql")
    return parser.parse_args(argv)


def print_rows(cursor, limit: int) -> None:
    if cursor.description is None:
        print(f"Statement completed. Rows affected: {cursor.rowcount}")
        return

    headers = [column[0] for column in cursor.description]
    print(" | ".join(headers))
    print("-" * min(len(" | ".join(headers)), 100))

    for count, row in enumerate(cursor, start=1):
        print(" | ".join("" if value is None else str(value) for value in row))
        if count >= limit:
            print(f"... output truncated at {limit} rows (raise it with --rows)")
            break


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)

    password = os.environ.get("PREMIA_DB_PASSWORD")
    if not password:
        print("PREMIA_DB_PASSWORD is not set.", file=sys.stderr)
        print("Set it first, for example: export PREMIA_DB_PASSWORD='...'", file=sys.stderr)
        return 2

    dsn = build_dsn(args)
    print(f"Connecting as {args.user}")
    print(f"DSN: {dsn}", flush=True)

    started = time.monotonic()
    try:
        connection = oracledb.connect(
            user=args.user, password=password, dsn=dsn, tcp_connect_timeout=args.timeout
        )
    except oracledb.Error as error:
        elapsed = time.monotonic() - started
        message = str(error)
        print(f"\nConnection failed after {elapsed:.1f}s", file=sys.stderr)
        print(message, file=sys.stderr)
        explanation = diagnose(message)
        if explanation:
            print(f"\nLikely cause: {explanation}", file=sys.stderr)
        return 1

    with connection:
        print(f"Connected in {time.monotonic() - started:.1f}s to Oracle {connection.version}\n")
        with connection.cursor() as cursor:
            if args.sql:
                cursor.execute(args.sql)
                print_rows(cursor, args.rows)
            else:
                cursor.execute(
                    """
                    select sys_context('userenv', 'db_name'),
                           sys_context('userenv', 'instance_name'),
                           sys_context('userenv', 'current_schema'),
                           to_char(sysdate, 'DD-MON-YYYY HH24:MI:SS')
                      from dual
                    """
                )
                db_name, instance, schema, now = cursor.fetchone()
                print(f"Database:       {db_name}")
                print(f"Instance:       {instance}")
                print(f"Current schema: {schema}")
                print(f"Database time:  {now}")

                cursor.execute("select count(*) from all_tables where owner = :owner", owner=args.user.upper())
                print(f"Tables visible to {args.user.upper()}: {cursor.fetchone()[0]}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
