"""Run a SQL query against InfluxDB for `brew formula-analytics`.

InfluxDB Cloud Serverless only serves SQL queries over Arrow Flight
(gRPC), which Homebrew's Ruby cannot speak without heavyweight native
dependencies, so `brew formula-analytics` runs this script inside the
virtualenv it manages instead.

Protocol:
- The InfluxDB token is read from HOMEBREW_INFLUXDB_TOKEN in the
  environment so it never appears in the process arguments.
- A single JSON object is read from standard input:
  {"host": "...", "database": "...", "query": "..."}
- Each result row is written to standard output as a JSON object on its
  own line (JSON Lines).
- Errors are written to standard error with a non-zero exit status.
- With --check the script exits successfully after verifying imports
  without reading a request, for `brew formula-analytics --setup`.
"""

import json
import os
import sys

import pyarrow.flight as flight

if "--check" in sys.argv[1:]:
    sys.exit(0)

request = json.load(sys.stdin)
# InfluxDB Cloud Serverless accepts a single Flight DoGet for a SQL query.
ticket = flight.Ticket(json.dumps({
    "database": request["database"],
    "sql_query": request["query"],
    "query_type": "sql",
}).encode())
options = flight.FlightCallOptions(
    headers=[(b"authorization", f"Bearer {os.environ['HOMEBREW_INFLUXDB_TOKEN']}".encode())],
    timeout=300,
)
with flight.FlightClient(f"grpc+tls://{request['host']}:443") as client:
    reader = client.do_get(ticket, options).to_reader()
    for batch in reader:
        for record in batch.to_pylist():
            print(json.dumps(record, default=str))
        # Stdout is block-buffered when piped: flush per batch, not per row,
        # so rows stream to brew as Flight delivers them without a syscall
        # per row.
        sys.stdout.flush()
