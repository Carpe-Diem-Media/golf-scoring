# GLS-92 · PostgreSQL test connection investigation

## November 17 incident

The shared DevCore TEST PostgreSQL log recorded 17 connection refusals on
2026-11-17 between 15:06:20 and 15:06:21 UTC (17:06:20–21 SAST).

| UTC second | Too many clients | Remaining slots reserved |
| --- | ---: | ---: |
| 15:06:20 | 2 | 4 |
| 15:06:21 | 7 | 4 |

The same minute contains statements referencing golf tables. The refusal
lines do not identify the golf test role. The original client logs and
concurrent process counts are unavailable. The burst establishes shared
server saturation, but neither the responsible client nor the number of
failed golf connections can be inferred. The reported 1,162 passing tests
do not rule out failed startup attempts.

## Connection budget

- The November integration commit `9e1ec41` and the current tree both set
  the sandbox pool size to 10 in `config/test.exs`. Each running test VM
  starts its own Repo. An idle Git worktree opens no connections.
- `Sandbox.unboxed_run/2` checks out an existing pool connection without
  the wrapping transaction and checks it back in afterward. Concurrent
  operations can occupy different slots in that pool. The number of call
  sites is not the number of additional connections.
- The event creation race test in
  `test/golf_scoring/competition/services/create_event_test.exs` also
  starts a standalone Postgrex barrier connection and stops it in cleanup.
  That extra connection is specific to the test.
- On December 12 the TEST server reported `max_connections = 100` and
  `superuser_reserved_connections = 3`. Neither the test database nor
  its role had an individual limit. Other projects share the server.
  Ten simultaneous ten-connection pools would exceed even the upper
  bound of 97 ordinary slots. No historical evidence establishes that
  this many suites were running.

## Reproduction on December 12

The tested tree at `6da9f02` matched merge commit `2e5d3c0`. After
`devcore-project doctor`, the application connection confirmed
`Mix.env() == :test` and both database and role `golf_scoring_test`.
The preflight counted ten client backends, all under that role. Only
one golf suite was launched. During the run a socket sample on the
allocated TEST port showed ten connections from the suite and eleven
from a separate process. The sample is not a peak measurement.

```sh
MIX_ENV=test devcore-project run test -- mix run -e 'Mix.Tasks.Test.run([])'
```

The run from 18:08:43 to 18:16:22 UTC used seed 374689 and 48 maximum
ExUnit cases. All 1,309 tests passed in 458.2 seconds. Neither the test
output nor the 1,165 PostgreSQL log lines observed during that interval
contained a connection-limit error. ExUnit emitted unrelated test-code
and Ash transaction-hook warnings. This run did not reproduce the burst.
It cannot establish how much headroom was available in November.

## If the warning recurs

Record the UTC window, exact sanitized PostgreSQL error and SQLSTATE,
test seed, active suite count and pool sizes. Compare server limits with
aggregate client counts from `pg_stat_activity` and a process-level
socket count on the allocated TEST port at the same time. Keep query
text, connection strings, credentials and unrelated client identities
out of the report. Correlate the client and server observations before
changing pool settings. No extra suites were launched to force saturation
on the shared service.
