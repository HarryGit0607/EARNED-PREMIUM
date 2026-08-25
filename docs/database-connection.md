# Premia database connection

## Connection details

| Setting | Value |
| --- | --- |
| Hostname | `10.0.0.18` |
| Port | `1532` |
| SID | `premia` |
| Username | `P10_DEMO` |
| Password | not stored here — see below |

This is an Oracle database reached by **SID**, not by service name. The two are
not interchangeable in a connect descriptor, so a connect string built with a
service name will be rejected by the listener with `ORA-12514` even when the
host and port are correct.

The resulting descriptor is:

```
(DESCRIPTION=(ADDRESS=(PROTOCOL=TCP)(HOST=10.0.0.18)(PORT=1532))(CONNECT_DATA=(SID=premia)))
```

## Credentials

The password is deliberately not committed. Supply it through the environment:

```bash
export PREMIA_DB_PASSWORD='...'
```

For Cloud Agents, add it under Cloud Agents → Secrets in the Cursor dashboard so
it is injected as an environment variable and redacted from logs, rather than
being pasted into a conversation.

## Connecting

Install the driver once, then run the helper:

```bash
pip install -r requirements.txt
export PREMIA_DB_PASSWORD='...'
python3 scripts/db_connect.py
```

`scripts/db_connect.py` uses the `oracledb` thin mode driver, so no Oracle
Instant Client or `tnsnames.ora` is required. It defaults to the settings in the
table above and reports the database name, instance, current schema, database
time, and the number of tables visible to the account.

To run a statement:

```bash
python3 scripts/db_connect.py --sql "select count(*) from pgim_product"
```

Any setting can be overridden by flag or environment variable
(`PREMIA_DB_HOST`, `PREMIA_DB_PORT`, `PREMIA_DB_SID`, `PREMIA_DB_SERVICE_NAME`,
`PREMIA_DB_USER`).

### Equivalent SQL*Plus commands

```bash
sqlplus P10_DEMO/'<password>'@10.0.0.18:1532:premia
sqlplus P10_DEMO/'<password>'@'(DESCRIPTION=(ADDRESS=(PROTOCOL=TCP)(HOST=10.0.0.18)(PORT=1532))(CONNECT_DATA=(SID=premia)))'
```

## Network reachability

`10.0.0.18` is a private RFC1918 address, so it is only reachable from a machine
on that internal network or across a VPN into it.

Cursor Cloud Agents cannot reach it. Their VMs run in an isolated network with
outbound access to the public internet only, so a connection attempt to
`10.0.0.18:1532` times out with `DPY-6005` rather than being refused. Worse, the
address collides with the private range of the VM's own cloud VPC, where
`10.0.0.18` resolves to an unrelated internal host — so even if routing existed,
it would not be this database.

To query the database from an agent, either run a self-hosted agent inside the
network that has a route to `10.0.0.18`, or expose the listener at an address the
agent can reach and keep the credentials in Secrets.

## Troubleshooting

| Error | Meaning |
| --- | --- |
| `DPY-6005` / `ORA-12170` | The listener was never reached: wrong host or port, a firewall dropping packets, or no network route. |
| `ORA-12505` | The listener is up but does not know this SID. Check the spelling. |
| `ORA-12514` | The listener is up but does not know this service name. This database expects a SID. |
| `ORA-01017` | Host, port, and SID are correct; the username or password is wrong. |
| `ORA-28000` | The account is locked and needs a DBA to unlock it. |
| `ORA-28001` | The password expired and must be reset. |

`scripts/db_connect.py` prints this explanation automatically for whichever of
these it hits.
