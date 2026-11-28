"""Grants a TCC service to clients on a throwaway hosted Mac (CI only).

The hosted macOS runner lets its own user write the TCC databases. This adds
rows so a test helper or the test build may use a service without a prompt.
Usage: python3 grant_tcc.py <user|system> <service> <client> [<client> ...]
A client with a slash is a path (client_type 1), otherwise a bundle id (0).
"""
import os
import sqlite3
import sys
import time

where, service, *clients = sys.argv[1:]
path = (os.path.expanduser("~/Library/Application Support/com.apple.TCC/TCC.db")
        if where == "user" else "/Library/Application Support/com.apple.TCC/TCC.db")
db = sqlite3.connect(path)
columns = [row[1] for row in db.execute("PRAGMA table_info(access)")]
now = int(time.time())
for client in clients:
    values = {
        "service": service, "client": client, "client_type": 1 if "/" in client else 0,
        "auth_value": 2, "auth_reason": 4, "auth_version": 1, "csreq": None,
        "policy_id": None, "indirect_object_identifier_type": 0,
        "indirect_object_identifier": "UNUSED", "indirect_object_code_identity": None,
        "flags": 0, "last_modified": now, "pid": None, "pid_version": None,
        "boot_uuid": "UNUSED", "last_reminded": now,
    }
    names = [c for c in columns if c in values]
    try:
      db.execute(
        f"INSERT OR REPLACE INTO access ({','.join(names)}) VALUES ({','.join('?' * len(names))})",
        [values[n] for n in names],
      )
      print(f"granted {service} to {client} in the {where} database")
    except sqlite3.Error as error:
      print(f"could not grant {service} to {client} in the {where} database: {error}")
db.commit()
