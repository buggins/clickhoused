# AGENTS.md

Guidance for AI coding agents working on **clickhoused**, a native D client library for ClickHouse.

## Project at a glance

- **What:** a pure-D client (connector) for ClickHouse over the **native TCP protocol** (port 9000; 9440 with TLS). It will be published on code.dlang.org as the dub package `clickhoused`. That name was confirmed free on 2026-10-29, and no other ClickHouse package exists on dub.
- **Repo:** `git@github.com:buggins/clickhoused.git`, default branch `main`. The author is Vadim Lopatin (GitHub `buggins`), who also maintains ddbc.
- **License:** BSL-1.0 (Boost), the same as Phobos, ddbc and mysql-native. This was decided on 2026-10-29. It could still change while the author is the sole contributor; see "Licensing rules" below.
- **Status:** 0.1.0 released on 2026-10-29 (tag `v0.1.0`), listed on code.dlang.org (https://code.dlang.org/packages/clickhoused), docs on https://clickhoused.dpldocs.info/. 0.2.0 (TLS) released on 2026-10-31; 0.3.0 (composite and extended types, #1–#7) released on 2026-10-31; 0.4.0 (geo, BFloat16, Time/Time64, exact float text: #19–#21, #24) released on 2026-11-01; 0.5.0 (Nested, Variant, Dynamic, JSON: #22, #29–#31) released on 2026-11-01; 0.6.0 (performance: #40, #42, #44, #46, #48, #50; benchmarks #36, #38) released on 2026-11-01; 0.9.0 (first release candidate: dbwire 0.8 #59/#63, API placement #55, #61, server benchmarks #53) prepared on 2026-11-07; 0.9.1 (second release candidate: code review fixes #69–#71, dbwire 0.9 #67, #75, #77) prepared on 2026-11-10. 0.9.2 (PooledConnection in a GC-collected object: dbwire 0.9.6, #81) prepared on 2026-11-12. 0.9.3 (I/O mode option `io_mode`: buggins/dbwire#83, #85, dbwire 0.9.8) prepared on 2026-11-18. 0.9.4 (`io`/`io_mode` checked by dbwire's `checkIoModeKeys`: #89, dbwire 0.9.9) prepared on 2026-11-23. 0.9.5 (`QueryResult.cancelled`: #94, dbwire 0.9.10) prepared on 2026-11-26. 0.9.6 (the pool drops connections the server closed while idle, dbwire's `IdleCheck`: #104, dbwire 0.9.13) released on 2026-12-04. 0.9.7 (release candidate for 1.0: `escapeParameter` #93, API stability #110, #111) released on 2026-12-30. 1.0.0 (stable API: README, "API stability"; dbwire 1.0) prepared on 2026-12-30: breaking changes of the stable API need 2.0. 1.1.0 (typed query parameters #119, rows without a struct #124) prepared on 2026-12-30.
  - New releases: update the version constants in `source/clickhoused/package.d` and `CHANGELOG.md`, then push a `vX.Y.Z` tag (the registry picks it up). Tag and publish only when the user asks.
- **`PLAN.md` (local and optional):** the detailed design plan is kept as a local, untracked file. It is excluded through `.git/info/exclude` and is not part of the repository, so it may be missing in your checkout.
  - If it is present, read it before making design-level changes and keep it up to date when a design decision changes. Never `git add` it.
  - If it is absent, this file is the reference. The `§` numbers below point to PLAN.md sections and can be ignored.

## Key design rules

1. **Pure D.** The wire protocol, column codecs, LZ4 and CityHash are written in D. The only dependency is **dbwire** (pure D, same author; see "dbwire" below). C libraries are allowed **only** as optional extras, and the default build has no C dependencies:
   - ZSTD: behind the `zstd` dub configuration, linked at build time.
   - OpenSSL (TLS): **loaded at run time** by our own loader (`dlopen`/`LoadLibrary` from druntime) when the first secure connection is made. It uses our own minimal declarations, with no binding package and no bundled DLLs. If it can't be loaded, only secure connections fail, with a clear `ClientException`.
2. **CityHash must be v1.0.2**, the version ClickHouse uses for compressed-block checksums. The current CityHash gives different results. Validate against vectors produced by ClickHouse.
3. **Dual I/O, thread and fiber (§4):**
   - `vibe-core` is an **optional** dependency. All vibe code sits under `version(Have_vibe_core)`. TLS doesn't use `vibe-stream:tls`: one OpenSSL decorator over memory BIOs serves both modes. Docs builds use `version(ClickHouseDocs)`.
   - Anything that can block (connect/DNS, socket I/O, timeouts, locks, semaphores, sleep) must go through `IoBackend` / `Transport`. **Never call `std.socket`, `core.sync`, `Thread.sleep` or vibe APIs directly from protocol, connection or pool code.**
   - The default `IoMode.auto_` selects vibe only when the call runs inside a vibe task, otherwise Phobos.
   - Use runtime interfaces, not templates. `Connection` stays a single non-templated class, which ddbc depends on.
4. **Connection invariants (§4.5):**
   - One query at a time; a busy flag throws on concurrent use.
   - A result holds the connection until it is drained or closed.
   - Cancel is the only operation allowed from another thread or task.
   - Any broken stream poisons the connection, which is never returned to the pool.
   - In fiber mode a connection is bound to the thread that created it.
5. **Revision-gated protocol fields:** every field that depends on the negotiated protocol revision must be guarded with an explicit `if (revision >= Revision.withXxx)` check (constants are in `protocol/codes.d`). Verify each one against ClickHouse `src/Core/ProtocolDefines.h`. A mistake desynchronizes the stream silently.
   - The client speaks revision **54460** (`Revision.client`, the same as clickhouse-go). The effective revision is `min(client, server)`.
   - The server gates its Hello fields on the *client's* revision, so the client must gate everything on the effective revision.
   - 54460 deliberately stays below:
     - sparse serialization (54465);
     - chunked packets (54470);
     - the new String size-stream encoding (54492).
     Raising it means implementing every feature in between.
6. **ddbc compatibility (§7):** keep the dynamic per-cell access layer, the column metadata, `QueryStats`, `formatLiteral`, and `ConnectionOptions.fromParams(string[string])` working. The planned ddbc driver depends on all of them.
7. **Decoders must be robust.** Malformed or truncated input throws `ProtocolException`. Never crash, and never allocate based on an unchecked length.

## Licensing rules (important)

clickhoused must remain pure BSL-1.0 code written for this project.

- **Other ClickHouse clients are reference only. Never copy or translate their code.** This includes clickhouse-c, clickhouse-cpp, clickhouse-go/ch-go and the ClickHouse server, all Apache-2.0, as well as the MIT- and BSD-licensed clients. Read them to understand the protocol, then write original D code with its own structure, names and comments. Line-by-line translation (C→D, Go→D, ...) counts as copying. Wire-format facts (packet layouts, field order, constants, type encodings) are fine to reproduce.
- **Only exception: CityHash v1.0.2** (ported in M4 to `compress/cityhash.d`, listed in `THIRD_PARTY_NOTICES.md`). It is an exact algorithm, so a port is unavoidable. Port it from ClickHouse's `contrib/cityhash102`, which is MIT (Copyright 2011 Google). Keep Google's MIT copyright and permission notice at the top of `compress/cityhash.d`, and list it in a third-party notices file. Note that clickhouse-c's comment calls its CityHash a "v1.0.3 variant"; ClickHouse's own header says the code predates the 1.0.3 algorithm change. Trust ClickHouse's `contrib/cityhash102`.
- **Write LZ4 from the LZ4 block format specification**, not from the reference library.
- If any other third-party code ever seems necessary, **stop and ask the user first**.
- The README must say the project is unofficial and not affiliated with ClickHouse, Inc. ("ClickHouse" is their trademark).

## dbwire

clickhoused builds on **dbwire** (`../dbwire`, https://github.com/buggins/dbwire, dub `dbwire:types`, `:io`, `:tls`, `:client`, `~>1.0`): the parts that are not ClickHouse-specific, shared with the planned SQL Server and Oracle connectors. Moved there in 0.9 (#59): the I/O layer, `BufferedReader`/`BufferedWriter`, TLS and the OpenSSL loader, `Int128`…`UInt256`, `Decimal`, `resolveTimeZone`, the base exceptions, `HostPort`/`HostSelection`/DSN parsing/failover (`connectFirst`), and the pool logic (`PoolCore`); in dbwire 0.9.1 (#75) the shortest float digits (`shortestDigits`).
- Changes to moved code go to dbwire: an issue and PR there (it has its own AGENTS.md and the same workflow), a dbwire release, then the version bump here.
- To build clickhoused against a local dbwire checkout: `dub add-local ../dbwire <version>` (the version the constraint expects, e.g. `1.0.0`), and `dub remove-local ../dbwire` afterwards. Never commit a `path` dependency.
- The old clickhoused module paths (`clickhoused.io.*`, ...) re-export the moved symbols in 1.x too, but only `clickhoused.io.backend` and what `import clickhoused` gives are promised to stay (decided 2026-12-30).
- Hot `BufferedReader`/`BufferedWriter` methods are templates in dbwire so they inline into clickhoused (LDC doesn't inline ordinary functions across separately compiled packages); keep it that way when adding hot paths.
- `BufferedReader`/`BufferedWriter` members must not take the names of clickhoused's protocol functions (a member hides a UFCS function).

## Layout

```
source/clickhoused/        library:
  package.d                public imports, version constants, clickhousedHasVibe
  connection.d             Connection (handshake, ping, query, exec, beginInsert, insert), QueryResult, QueryStats
  insert.d                 Inserter (addRow / addStruct / send / flush / finish / abort), appendValue, quoteIdentifier
  mapping.d                struct mapping: @column, @ignore, columnNames, readValue, RowRange (query!T)
  literal.d                formatLiteral (SQL literals)
  row.d                    ResultRows, ResultRow, ResultCell: rows without a struct (QueryResult.rows)
  parameters.d             QueryParameters, parameters(): typed values for {name:Type} placeholders
  settings.d               ConnectionOptions (+ fromDsn over dbwire's Dsn, fromParams); re-exports HostPort, HostSelection
  pool.d                   ConnectionPool, PooledConnection (RAII): typed wrappers over dbwire's PoolCore/PoolLease;
                           re-exports PoolOptions
  exception.d              ClickHouseException (= dbwire DbException) > ServerException, and dbwire's ClientException /
                           ConnectionException / ProtocolException
  block.d                  Block, readBlock / writeBlock (native format)
  io/                      buffer.d (dbwire's BufferedReader/Writer + the ClickHouse encodings as UFCS free functions:
                           readUVarInt, readString, readBytes, writeUVarInt, writeString); transport.d, backend.d,
                           phobos.d, vibecore.d, mock.d, openssl.d, tls.d: re-exports of dbwire.io.* / dbwire.tls.*
                           (moved in 0.9); testdata/: certificates for the TLS integration server
  protocol/                codes.d (packet codes, Revision constants), packets.d (Hello, Query, Exception, Progress, ...),
                           testserver.d (ScriptedServer: scripted mock server for unit tests, unittest builds only)
  types/                   column.d (Column base: typed getters, FixedColumn!T), factory.d (createColumn), array.d (ArrayColumn),
                           lowcardinality.d (LowCardinalityColumn), wideint.d (WideIntColumn; Int128…UInt256 from dbwire),
                           decimal.d (DecimalColumn; Decimal from dbwire), ip.d (IPv4, IPv6 and their columns),
                           tuple.d (TupleColumn), map.d (MapColumn), geo.d (GeoPoint, geo type aliases), variant.d (VariantColumn, Geometry), dynamic.d (DynamicColumn), json.d (JsonColumn), textlist.d (parsing [..], (..) and {k:v}
                           text for appendString),
                           numeric.d (+ BFloat16Column), floattext.d (formatFloat: server float text), string.d,
                           datetime.d (re-exports dbwire's resolveTimeZone), time.d (TimeColumn, Time64Column), misc.d (UUID, Enum, Nullable, Nothing),
                           parser.d (type-name parser), package.d (imports all)
  compress/                cityhash.d (CityHash v1.0.2 port, MIT), lz4.d (LZ4 block codec), zstd.d (libzstd binding,
                           `zstd` configuration only), frame.d (Compression enum, frames, CompressedInput/Output)

integration-tests/         shared harness (dub subpackage `clickhoused:integration-tests`).
                           Tests are listed in `allTests` in source/integrationtests/harness.d.
integration-tests-phobos/  runner for thread mode
integration-tests-vibe/    runner for fiber mode: depends on vibe-core and runs the tests inside a vibe task
integration-tests-vibe1/   the same fiber-mode tests against vibe-core 1.22.6 (sources shared with integration-tests-vibe)
examples/                  dub subpackages: basic (`:example-basic`), vibe (`:example-vibe`); read CLICKHOUSE_DSN
bench/                     benchmarks (dub subpackage `:bench`, local runs only): runner.d (cases, timing, GC stats),
                           offline.d (decode/encode from memory), compression.d (LZ4/ZSTD/CityHash),
                           api.d (SELECT/INSERT over a scripted transport, per-cell getters), server.d (`--suite server`:
                           SELECT/INSERT/latency against CLICKHOUSE_HOST), server-reference.sh (clickhouse-client floor);
                           results in doc/benchmarks.md
```

To add an integration test, write a `void function()` that throws on failure in an `integrationtests.*` module, and append it to `allTests` (set `needsServer` if it talks to ClickHouse). Mode-specific tests are registered by the runners:
- `threadTests` in `integration-tests-phobos/source/app.d`;
- `vibeTests` in `integration-tests-vibe/source/vibetests.d` (these may import vibe-core). Both runners then pick it up. Server tests use `connectToServer()` from `integrationtests.server`, and the `firstBlock()` helper in `integrationtests.basic`.

The root `/docs/` folder is generated API documentation (`dub build -b docs`) and is git-ignored. Hand-written documentation goes to `doc/`.

Other files:
- `.github/workflows/ci.yml`: CI with three jobs.
  - `test`: Linux/Windows/macOS × DMD/LDC, plus the minimum frontend 2.097.
  - `integration`: a ClickHouse service container for 23.8, 25.8, 26.8 and latest.
  - `lint`: dscanner, dfmt and the docs build.
- `.editorconfig`: editor and dfmt settings.
- `CONTRIBUTING.md`: contributor rules, including licensing.

## Local environment

- WSL2 Linux. The compiler is **LDC 1.36.0** (`ldc2`, frontend 2.106); **DMD is not installed**. DUB 1.36.0.
- The target minimum D frontend is **2.097**, the same as ddbc. ddbc depends on clickhoused, and dub enforces the compiler requirements of the dependencies of *all* configurations, so a higher minimum here would break every ddbc build on older compilers. Don't use language or Phobos features newer than 2.097 without the user's agreement. For example, `std.logger` is 2.101+, so fall back to `std.experimental.logger`.
  - Old frontends warn about things newer compilers accept, notably unreachable statements after a `throw` in a `version`/`else` branch, and dub turns warnings into errors.
  - Before pushing, build and test with LDC 1.27.1: download `https://github.com/ldc-developers/ldc/releases/download/v1.27.1/ldc2-1.27.1-linux-x86_64.tar.xz` into the scratchpad, then run dub with `--compiler=<path>/bin/ldc2`.
- A **ClickHouse 26.11 server runs locally**:
  - native protocol `localhost:9000`, HTTP `localhost:8123`;
  - user `default` with no password;
  - **server timezone `Europe/Lisbon`**, not UTC, which helps exercise DateTime timezone handling.
- A **ClickHouse 23.8 container** (the oldest supported version) for compatibility checks:
  - start it with `docker start clickhoused-ch23`; run tests with `CLICKHOUSE_HOST=localhost:19000`;
  - if it's missing, create it with `docker run -d --name clickhoused-ch23 -p 19000:9000 -e CLICKHOUSE_SKIP_USER_SETUP=1 clickhouse/clickhouse-server:23.8`.
  - Old servers type literals more strictly. For example, `[-1, 0, 1761741296789]` fails on 23.8 (no common supertype), so build such values with `toInt64(arrayJoin(['-1', ...]))`.
- The `clickhouse` binary (26.2) is available for `clickhouse client` and `clickhouse local`. It is handy for producing golden data, e.g. `clickhouse client -q "SELECT ... FORMAT Native" > file.bin`. Docker is available for testing other server versions with the `clickhouse/clickhouse-server` images.

## Commands

The package recipe format is **`dub.json`**, matching the author's other packages (ddbc, hibernated). Don't use `dub.sdl`, and never the legacy name `package.json`. Each subpackage (`integration-tests*`, `examples/*`) gets its own `dub.json` in its directory, listed in the root `subPackages` array by path.

```sh
dub build                                     # library, thread mode only (no dependencies)
dub test                                      # unit tests (no server needed)
dub run :integration-tests-phobos             # integration tests, threads
dub run :integration-tests-vibe               # integration tests, vibe.d fibers (downloads vibe-core on first run)
CLICKHOUSE_HOST=localhost:9000 dub run :integration-tests-phobos   # also run tests that need a server
CLICKHOUSE_COMPRESSION=lz4 ...                # run the whole suite with network compression (none/lz4/zstd)
dub test -c zstd                              # unit tests including the libzstd binding

dub run dscanner@0.15.2 -- --styleCheck .                 # lint (CI fails on any warning)
dub run dfmt@0.15.2 -- --inplace $(git ls-files '*.d')    # format (CI fails if this changes files)
dub build -b docs                                         # generate API docs into /docs/
dub run :bench -b release [-- --filter decode/]          # benchmarks (doc/benchmarks.md); compare the min column
CLICKHOUSE_HOST=localhost:19268 dub run :bench -b release -- --suite server   # against a release server (doc/benchmarks.md)
```

Run the lint and format commands before committing D code. The tool versions are pinned so CI results stay stable. dfmt 0.15.2 mangles lambdas with attributes (`() nothrow {` becomes `() nothrow{`), so use named nested functions instead. It also merges `@safe return` into `@safereturn`; avoid the `return` attribute. dfmt sometimes needs two passes to settle; run it twice when it changes files.

Notes:
- `vibe-core` is an **optional** dependency of the root package, so a plain `dub build` never includes it.
- `dub.selections.json` files are git-ignored. A root `dub.selections.json` that lists vibe-core would silently enable vibe support in root builds, so never commit one.
- The vibe runner keeps its own selections file in `integration-tests-vibe/`, which keeps the root build free of vibe.
- vibe-core 2.14 prints many `@safe` deprecation warnings from its own sources under LDC 1.36. They come from vibe-core itself and are harmless.

## Related local repositories (read-only references)

- `../mysql-native`: the model for dual Phobos/vibe I/O. Key files:
  - `source/mysql/protocol/sockets.d` (socket interface with two implementations);
  - `source/mysql/impl/connection.d` (runtime socket-type selection, `openSocket` callback);
  - `source/mysql/impl/pool.d` (a vibe-only pool, a limitation we avoid);
  - `integration-tests*/` (the shared harness plus two runners).
- `../ddbc`: the author's JDBC-like DB abstraction; clickhoused gets a driver for it later (milestone M6). Key files:
  - `source/ddbc/core.d` (Driver, Connection, Statement, ResultSet, DialectType);
  - `source/ddbc/common.d` (DriverFactory, pool);
  - `source/ddbc/drivers/mysqlddbc.d` (the closest model).
  - Known hazard there: the per-connection `core.sync.mutex.Mutex` is recursive and owned by a thread, so it does not protect against two vibe fibers on one thread. The ClickHouse driver must use the lock that clickhoused provides for the active I/O mode.
- `../hibernated`: the author's Hibernate-like ORM built on ddbc. A ClickHouse dialect is planned after the ddbc driver (milestone M7). Key files:
  - `source/hibernated/dialect.d` (the abstract `Dialect`);
  - `source/hibernated/dialects/*.d` (MySQL, PostgreSQL, SQLite);
  - `source/hibernated/metadata.d` (`getCreateTableSQL` hardcodes `CREATE TABLE` without a dialect hook);
  - `source/hibernated/session.d` (`beginTransaction` calls `setAutoCommit(false)`).
  - ClickHouse facts that shape the dialect (checked on 26.2):
    - CREATE TABLE needs `ENGINE = MergeTree ORDER BY ...`;
    - `UPDATE` works only with `SETTINGS enable_block_number_column=1, enable_block_offset_column=1`;
    - `DELETE FROM` works on MergeTree;
    - transactions return `NOT_IMPLEMENTED`;
    - there is no auto-increment, and no foreign keys or unique indexes.
  - Driving clickhoused needs nothing hibernated-specific; everything goes through ddbc.

- `../../git/ClickHouse` (i.e. `/home/lve/git/ClickHouse`): a full clone of the ClickHouse repository. **Another agent uses it to work on ClickHouse issues.** Consult it whenever ClickHouse source is needed (protocol, serializations, compression), but follow these rules:
  - Never modify, check out, stash, clean, fetch or build anything there. The current branch and working tree belong to the other agent.
  - The working tree may be on the other agent's feature branch with unfinished edits. Read the upstream version with `git -C /home/lve/git/ClickHouse show origin/master:<path>`. Search it with `git -C /home/lve/git/ClickHouse grep <pattern> origin/master -- <paths>`.
  - Useful paths:
    - `src/Core/Protocol.h`, `src/Core/ProtocolDefines.h` (packet codes, revision constants);
    - `src/Server/TCPHandler.cpp`, `src/Client/Connection.cpp` (both sides of the protocol);
    - `src/DataTypes/Serializations/` (column wire formats);
    - `src/Compression/` (compressed-block framing, LZ4/ZSTD codecs);
    - `contrib/cityhash102/` (the exact CityHash v1.0.2 used for checksums).

Don't modify any of these repositories unless the user explicitly asks.

## External references

- ClickHouse sources: https://github.com/ClickHouse/ClickHouse. A local clone is available; see "Related local repositories" above.
- Native protocol docs: https://clickhouse.com/docs/en/native-protocol/basics
- Reference clients: clickhouse-cpp, clickhouse-go v2 / `ch-go` (cleanest low-level code), clickhouse-rs / klickhouse.
- vibe-core 2.14:
  - `vibe.core.net` (`connectTCP`, `TCPConnection`)
  - `vibe.core.sync` (`TaskMutex`, `LocalTaskSemaphore`, `TaskCondition`)
  - `vibe.core.core` (`runTask`, `sleep`, `yield`, `Task.getThis`)

## Protocol behaviour learned from the real server

- A `QueryResult` keeps the connection busy until it is exhausted or `close()`d. Taking `.front` alone is not enough.
- After most `ServerException`s the connection stays usable. Errors the server detects while still reading the Query packet (unknown setting name, unparsable setting value) are different: the server closes the connection right after sending the exception, and the next call fails with `ConnectionException`.
- Settings are sent with the IMPORTANT flag, so unknown names fail with code 115 instead of being silently ignored.
- Profile-event blocks (`String`, `DateTime`, `UInt64`, `Enum8`, `Int64` columns) arrive with every query at revision ≥ 54451, so their column types must always be decodable.
- `getSetting()` returns the narrowest integer type (e.g. `UInt8`), not `UInt64`.
- **INSERT flow:**
  1. The client sends the query (`INSERT INTO t (a, b) VALUES`) plus an empty block.
  2. The server replies with `TableColumns` (optional), then a header Data block with the expected names and types.
  3. The client sends Data blocks, then an empty block, which ends the data. Never send a 0-row block in the middle: it ends the insert.
  4. The server replies with `EndOfStream` or `Exception`.
- **The server sends profile events after every block the client sends.** The inserter drains pending packets after each block (`Transport.dataAvailable`); otherwise both sides can block on full socket buffers.
- **After an `Exception` during an insert,** the server discards client data until the empty end block arrives. The client must send that block if it hasn't already, or the connection stays desynchronized.
- **Native inserts get no Progress packets**, so `Inserter.finish` reports `writtenRows = rowsSent`. Inline `INSERT ... VALUES (...)` and `INSERT ... SELECT` do report progress, and run fine through `exec()`.
- **A `TableColumns` packet means the server is waiting for data** (an INSERT, or the `input()` function). `query()`/`exec()` end such an insert with no rows and throw a `ClientException`. `INSERT ... SELECT ... FROM input('structure')` works through `beginInsert` when the query ends with `FORMAT Native` (without it: "Unknown format"); the header block has `input()`'s columns.
- **Raise errors where the stream is still intact outside `Connection.guarded`.** `guarded` closes the connection on any non-server exception.
- **Network compression** (`ConnectionOptions.compression`):
  - The Query packet carries a compression flag. The client also sends `network_compression_method`, so the server compresses its replies with the same method.
  - Only the block part of Data, Totals and Extremes packets is compressed, in both directions. Packet codes and table names are not.
  - At our revision, profile events and log blocks stay uncompressed; they are compressed only from revision 54481.
  - Each block ends at a frame boundary, and `readDataBlock` checks this.
  - All client Data packets are compressed, including the empty end-of-data blocks. Use `Connection.blockReader`/`blockWriter`, `readDataBlock`, `writeEndOfData` and `flushBlock`; never write blocks to `writer` directly.
  - The server may send method NONE (`0x02`) frames even with compression on.
- **Thread/fiber mode (M5a):**
  - `IoMode.auto_` picks the vibe backend only inside a vibe.d task (`inVibeTask()`); `Connection.ioBackend` reports the choice.
  - `VibeTransport` maps end of stream to `read() == 0`, timeouts to `ConnectionException`, and lets vibe's `InterruptException` propagate unchanged (the connection is then closed).
  - A fiber-mode connection is bound to its thread; use from another thread throws `ClientException`.
  - `yieldBetweenBlocks` calls `IoBackend.yieldNow()` after each received block.
- **Cancel:**
  - `Connection.cancel()` writes the 1-byte Cancel packet straight to the transport. It's safe from another thread/task while a result is being read, and refused during an insert.
  - The server answers a cancel with `EndOfStream` and ignores a Cancel that arrives when no query is running.
  - `QueryResult.close()` cancels and discards (server errors ignored); `QueryResult.drain()` reads to the end without cancelling. `exec()` uses `drain()`: never cancel a DDL statement.
  - A cancelled query ends exactly like a complete one (`EndOfStream`, no error), except that the server skips the `ProfileInfo` packet: it sends it only when the query ran to its end (checked on 23.8 and 26.12). `QueryStats.cancelled` = a Cancel was sent and no `ProfileInfo` came (#94). DDL and `INSERT ... SELECT` never get a `ProfileInfo`; with `partial_result_on_first_cancel = 1`, 23.8 ends the first cancel with the partial rows and a `ProfileInfo`, 26.12 without.
- **Connection strings and failover (M5b):**
  - DSN: `clickhouse://user:pass@h1:9000,h2/db?param=...`. Known parameters are options; `pool_*` parameters are for `PoolOptions.fromDsn`; anything else becomes a server setting.
  - `secure`/`tls` turn on TLS (`ConnectionOptions.secure`, `tls`: CA file, client certificate, server name, `skip_verify`). The port defaults to 0, meaning 9000, or 9440 with TLS; `Connection.host` reports the port in use.
  - Connecting tries each host: network and protocol errors move to the next host, a server-rejected login doesn't. `Connection.host` reports the chosen host.
- **Connection pool (M5b):**
  - Thread mode: one shared `SubPool` (`ThreadPoolSync`: mutex and condition).
  - Fiber mode: one `SubPool` per thread (`FiberPoolSync`: no-op lock and a vibe manual event, since tasks on a thread don't preempt each other), chosen by `IoMode` like connections.
  - Expiry and health checks are lazy, on acquire/release; never do I/O while holding the lock.
  - Returned connections that are closed, busy or too old are closed, not reused.
- **Struct mapping (M5c):**
  - `Connection.query!T`/`queryRow!T`/`queryValue!T`/`insert(table, range)` are member templates. UFCS can't add them, because a member named `query` hides free functions.
  - Fields map by name (`@column`, `@ignore`), and extra result columns are ignored.
  - `readValue!T` is the read-side counterpart of `appendValue`.
  - A failed column binding closes the result, so the connection doesn't stay busy.
  - `insert(table, structs)` aborts (closes the connection) when a value doesn't fit.
- **vibe-core versions:** the optional dependency accepts `>=1.22.0 <3.0.0`.
  - Downstream projects (ddbc's example) pin vibe-core 1.x, and dub activates an optional dependency whenever the root has it, so a too-narrow range breaks *their* dependency resolution.
  - `:integration-tests-vibe1` runs the vibe tests against vibe-core 1.22.6; `vibecore.d` must compile with both 1.x and 2.x.
- **TLS** (`io/tls.d`): `TlsTransport` wraps the raw transport in `Connection.connectTo`; `TlsContext.client` is fetched once before the host loop, so a missing OpenSSL or a bad certificate file fails immediately with a `ClientException`, while handshake and verification failures are `ConnectionException`s that move on to the next host.
  - Integration tests over TLS: `sh integration-tests/tls/start-server.sh [tag] [port] [name]` starts a ClickHouse container with TLS on 9440 (mapped to 19440 by default) using the certificates in `source/clickhoused/io/testdata`; then set `CLICKHOUSE_SECURE=1`, `CLICKHOUSE_TLS_CA`, `CLICKHOUSE_TLS_DIR` and `CLICKHOUSE_TLS_CERT_USER=cert_user` (see `integrationtests.server`). The whole suite then runs encrypted, plus the `needsTls` tests.
  - On Windows, closing a socket with unread data resets the connection, which can discard data in transit (a close_notify included).
  - Trusted CAs without `tls.caFile`: OpenSSL's default paths, plus on Windows the `ROOT` system store imported through crypt32. macOS needs Homebrew's `openssl@3`; the system LibreSSL is not used.
  - The TLS code and its unit tests live in dbwire (`dbwire:tls`; switches `DBWIRE_REQUIRE_OPENSSL`, `DBWIRE_TLS_PUBLIC_HOST`); clickhoused tests TLS through the integration suite.
- **ZSTD** is optional. The `zstd` dub configuration defines `version (ClickHousedZstd)` and links `libzstd`. Test it with:
  - `dub test -c zstd`;
  - `CLICKHOUSE_COMPRESSION=zstd dub run :integration-tests-phobos --override-config=clickhoused/zstd`.

## Initial type scope

The first implementation supports **basic types only**:
- `(U)Int8`–`(U)Int64`, `Float32`/`Float64`, `Bool`;
- `String`, `FixedString(N)`;
- `Date`, `Date32`, `DateTime[(tz)]`, `DateTime64(p[, tz])`;
- `UUID`, `Enum8`/`Enum16`;
- `Nullable(T)` of the types above.

`Array(T)` (#1), `LowCardinality(T)` (#2) and `Int128`/`UInt128`/`Int256`/`UInt256` (#4) `Decimal` (#3), `IPv4`/`IPv6` (#5), `Tuple` (#6), `Map` (#7), geo types (#19), `BFloat16` (#20), `Time`/`Time64` (#21), `Nested` (#22), `Variant` (#29), `Dynamic` (#30) and `JSON` (#31, as text) are supported too. Everything else comes later (tracking issue #10):
- nothing left from tracking issue #10; the design of Variant, Dynamic and JSON is in PLAN.md §14.

These types are implemented (milestone M2). An unsupported type must fail with a clear `ClientException` that names the type, never with a desynchronized stream.

Column conventions:
- Every column keeps its values raw, as on the wire, in a public array (`data`, or `bytes` for FixedString), and converts on access. For example, `DateTimeColumn.data` is `uint[]` epoch seconds, and `opIndex` returns a `SysTime`.
- Every column implements the base `Column` getters that make sense for it: `getLong`, `getUlong`, `getDouble`, `getBool`, `getString`, `getBytes`, `getDate`, `getSysTime`, `getUUID`, `getDuration`, `getVariant`, `isNull`. The others throw `ClientException`.
- `getString` must produce exactly the server's `toString()` text. The integration tests check this against the server.
- Wrap values in a `Variant` with `makeVariant`. It strips `const`, so `get!T` works, and confines the `@trusted` code to one place.
- DateTime columns without a timezone parameter get the server timezone from the handshake.
- Timezones are resolved with `PosixTimeZone`. On Windows, which has no tz database, they fall back to UTC: the point in time stays correct, only the presentation differs.
- Every column has `getQuotedString`, its value as ClickHouse writes it inside an array (`'...'` with backslash escapes for strings, dates, times, UUIDs and enums; `NULL`; FixedString keeps its zero padding there, unlike `getString`). Columns opt in to quoting through `quotedInText`.
- Every column also implements the appenders that mirror the getters: `appendLong`, `appendUlong`, `appendDouble`, `appendBool`, `appendString` (parses non-string types), `appendBytes`, `appendDate`, `appendSysTime`, `appendUUID`, `appendDuration`, `appendNull` (Nullable only), `appendDefault`, and `truncate`.
  - Conversions are range-checked, and a failed append must leave the column unchanged.
  - `appendString` for DateTime types parses the text in the column timezone.

Float text: the server writes floats as the shortest decimal that reads back exactly (dragonbox/zmij), in plain notation when the decimal point position n (value = 0.digits × 10^n) satisfies -6 < n <= 21, else `d.ddde-7` (no `+`); every NaN is `nan`, negative zero `-0`. `formatFloat` (`types/floattext.d`) reproduces it with dbwire's `shortestDigits` (exact digit generation, moved to dbwire in 0.9.1, #75) and ClickHouse's layout (`formatDigits` with `FloatLayout(-6, 21, false, false, 1)`, dbwire 0.9.3); it was checked against ~765k server values (same on 23.8 and 26.x).

Time (#21): `Time` is an `Int32` of seconds, `Time64(p)` an `Int64` of 10^-p second ticks (a Decimal64 on the server, p 0 to 9). Signed spans within ±999:59:59 (server conversions saturate there; our appenders throw). Text `[-]hh:mm:ss[.fff]`: 2 hour digits, 3 from 100 hours on, exactly p fraction digits, sign kept for `-00:00:00.25`; quoted inside arrays. The server parses `h:mm:ss` (1–3 hour digits), `m:ss`, `s`, without checking minutes/seconds against 60. Since 25.6; before 25.12 it needs `enable_time_time64_type=1` (the tests `SET` it), and on 25.x `toTime` is an older, different function: use `CAST(x AS Time)`.

BFloat16 (#20): the upper 16 bits of a Float32. The server converts to it by truncation (`BFloat16(Float32)` keeps the high half), not round-to-nearest; `BFloat16Column` does the same, except that a NaN stays a NaN. Not on 23.8.

Nested (#22): with `flatten_nested = 1` (default) the server splits `n Nested(a T, b U)` into columns `n.a Array(T)`, `n.b Array(U)` and checks on insert that a row's arrays have equal lengths. With `flatten_nested = 0` (session setting at CREATE time) the column keeps the type `Nested(a T, b U)`, sent with that name and exactly the bytes of `Array(Tuple(a T, b U))` (same on 23.8 and 26.11); `createColumn` builds that ArrayColumn under the Nested name. Subcolumns `n.a` can still be selected. Nested can nest; Nullable/LowCardinality of it are invalid.

JSON (#31): by default (our revision gets object serialization V1) the server sends typed/dynamic paths and binary shared data; we only read the STRING form (`UInt64` 1, then one `String` per row), which `output_format_native_write_json_as_string=1` gives on 24.10+ (`Connection.mergedSettings`, option `simpleNativeFormats`). The server accepts STRING on insert too, but **closes the connection when it can't parse a JSON text** (code 117 then reset), so `JsonColumn.appendString` validates with `std.json` (must be an object). `Nullable(JSON)` exists (prefix before the null map); JSON is quoted like a string inside arrays/tuples; `dynamicType` of a JSON value is `JSON`. JSON type arguments (`max_dynamic_paths=N`, `` `a.b` UInt32 ``, `SKIP`, `SKIP REGEXP '...'`) are kept as one raw `TypeArg`. On 25.8 `map('k', number, 'v', toString(number))` fails (no supertype); build JSON text with `concat` in tests.

Dynamic (#30): at our revision (54460 < 54473) the server sends structure V1: `UInt64` 1, `VarUInt` max types (= count), `VarUInt` count, type names, then a `Variant(types..., SharedVariant)` sorted by name (byte-wise, as the server sorts). `SharedVariant` holds binary type encoding + RowBinary values for types beyond `max_types`; we keep them as raw bytes (copyable, not readable). On 25.6+ `Connection.mergedSettings` adds `output_format_native_use_flattened_dynamic_and_json_serialization=1` (option `simpleNativeFormats`), giving FLATTENED (`UInt64` 3): count, type names (listed order), a `UInt8` index per row (count = NULL; wider index types only above 255 types, which we reject), then each type's column. We always write V1 without SharedVariant values (accepted by every server; checked); type names must be canonical (`appendTyped` canonicalizes via the parser) because the server sorts by its canonical names. Server inference for inserted text: Int64 (UInt64 above the Int64 range), Float64, String, Bool, Date, DateTime/DateTime64(9), Array(Int64), unnamed Tuple, Map.

Variant (#29): the type name lists the alternatives sorted by name, which numbers them (`Geometry` is the exception: a fixed order `LineString, MultiLineString, MultiPolygon, Point, Polygon, Ring, MultiPoint`, MultiPoint added in 2026). Prefix: `UInt64` discriminators mode, 0 (basic) in Native, then the alternatives' prefixes; data: `UInt8` discriminator per row (255 = NULL), then each alternative's column for its rows. No Nullable alternatives, no Nullable/LowCardinality of Variant. The server refuses "similar" alternatives (Date with DateTime64, String with LowCardinality(String), ...) unless `allow_suspicious_variant_types=1`. `toString` of a NULL Variant differs by version (`ᴺᵁᴸᴸ` on 25.8, empty on 26.x). Types with a `@system` copy (std.variant.Variant) need attribute inference in the mapping templates: don't put explicit `@safe` back on `RowRange`, `readStruct`, `query!T`, `queryRow!T`, `queryValue!T`, `insert`.

Geo types (#19): named aliases (`Point` = `Tuple(Float64, Float64)`, `Ring`/`LineString` = `Array(Point)`, `Polygon` = `Array(Ring)`, `MultiLineString` = `Array(LineString)`, `MultiPolygon` = `Array(Polygon)`); the server sends the alias names and the underlying wire format. 23.8 has Point, Ring, Polygon, MultiPolygon only; LineString/MultiLineString and `Geometry` (a Variant, #9) are newer.

Map (#7): on the wire exactly `Array(Tuple(K, V))` (same bytes on 23.8 and 26.11; the newer MergeTree map serialization versions don't affect the native protocol), so `MapColumn` wraps an `ArrayColumn` of a `TupleColumn`; a LowCardinality key's prefix comes before the offsets. Text `{'a':1}`; maps keep order and may repeat keys.

Tuple (#6): elements are serialized column after column; state prefixes pass through in element order. Text is `(1,'a')`, with elements quoted as inside arrays; named tuples print the same. The native protocol sends named tuple types on one line, but 26.x `toTypeName` prints them over several lines; the type parser accepts both. Struct mapping uses `TupleColumn.fieldPositions`: by name if the tuple is named and has every field, else by position.

IP addresses (#5): `IPv4` is a `UInt32` (1.2.3.4 = 0x01020304), `IPv6` 16 bytes in network order; both are quoted inside arrays. IPv6 text follows the BSD `inet_ntop` rules as in ClickHouse's `formatIPv6`: the longest run (first on ties, at least 2) of zero groups becomes `::`, lowercase hex, and a dotted tail when the run starts at 0 and has length 6 (`::1.2.3.4`) or 5 followed by `ffff` (`::ffff:1.2.3.4`). IPv4 text for an IPv6 value gives the mapped address.

Decimal (#3): the server names every decimal `Decimal(P, S)` and prints it without trailing fractional zeros (`1.5`, `100`), unquoted inside arrays (same on 23.8 and 26.x). Text with more fractional digits than the scale is truncated towards zero, as the server does (`toDecimal32('1.555', 2)` = 1.55).

Wide integers (#4): `WideInt!(bits, signed)` holds little-endian 64-bit words; no arithmetic (convert to `BigInt`, or `std.int128.Int128` when `haveStdInt128`, frontend 2.100+). The minimum frontend 2.097 has no `std.int128`/`core.int128`, so that interop is compiled only when available.

LowCardinality (#2) is decoded natively; the client no longer sends `low_cardinality_allow_in_native_format=0`.
- Wire format (checked against server bytes): a per-column **state prefix** (`UInt64` key version 1) comes before the data, and before the offsets of an enclosing Array; `Column.readStatePrefix`/`writeStatePrefix` pass through Array and Nullable (later Tuple and Map). A block without rows has no column data at all, so no prefix either.
- Data: per part, a `UInt64` index type (width in the low byte, plus `HasAdditionalKeys` 1<<9 and `NeedUpdateDictionary` 1<<10; the global-dictionary bit 1<<8 is invalid in the native format), the keys (count + column of the inner non-Nullable type), the row count, and the indexes. For `LowCardinality(Nullable(T))` index 0 is NULL. A column's data may come in several parts.
- `LowCardinalityColumn.values` is a plain column of the inner type; `Block.column!C` falls through to it. Writing builds a dictionary in order of first appearance; ClickHouse writes nothing for a column with no values (elements of empty arrays).
- The server rejects LowCardinality of numbers and dates unless `allow_suspicious_low_cardinality_types=1` (the integration tests set it).

## Conventions

These are proposed; refine them when code lands.

- Module names: `clickhoused.<area>.<name>`. Public API is re-exported from `clickhoused/package.d`.
- Use `@safe` by default, with small `@trusted` blocks only in the I/O and reinterpret-cast hot paths, each with a comment explaining why it is safe.
- **Every public symbol gets a Ddoc comment** (`///` or `/++ ... +/`), following common D library practice. Docs are generated on dpldocs.info, and dscanner flags undocumented public declarations. Use the standard Ddoc sections where useful (`Params:`, `Returns:`, `Throws:`, `See_Also:`), and `/// ditto` for groups.
- **Put small unit tests inside modules**, next to the code they test. A `///` documented unittest right after a public symbol becomes its usage example in the docs; prefer that for public API. Plain `unittest` blocks are fine for internal details.
- Every column type needs a golden-bytes unit test and an INSERT→SELECT round-trip integration test in **both** I/O modes. Cover NULLs, empty arrays, extreme values and non-UTC timezones.
- Commit only when the user asks.
- **Before committing, run `/code-review`** on the changes. If it reports findings that make sense to fix, list them for the user with your verdict and the proposed action for each, and ask which to apply; don't fix them or commit on your own. Mention the findings you consider wrong too, with the reason.
- Work goes through GitHub issues and pull requests: each feature or fix has an issue, is developed on a feature branch, and lands through a PR that says `Closes #N`. The author merges; releases and tags only on request.
- Follow the milestone order:
  - M0: scaffold (done);
  - M1: wire, Phobos backend, first query (done);
  - M2: read **basic types only** (see "Initial type scope" below) (done);
  - M3: insert (done);
  - M4: LZ4/ZSTD compression (done);
  - M5: high-level API, vibe backend and pool → **0.1.0** on code.dlang.org (done, released);
  - M6: ddbc driver (done, in ddbc 0.8.0);
  - M7: hibernated dialect (hibernated PR #99);
  - M8: TLS (done, 0.2.0), composite and extended types (#1–#7 done, 0.3.0; #8 split into #19–#22: #19–#21 in 0.4.0, #22 in 0.5.0) and production features;
  - M9: Variant/Dynamic/JSON (#9 split into #29–#31, done, 0.5.0); benchmarks and a first performance pass (PLAN.md §15; done, 0.6.0); server benchmarks and the move to dbwire (done, 0.9.0); release candidates 0.9.x, API freeze → 1.0 (done, 1.0.0); typed query parameters and the row view (done, 1.1.0); external tables are postponed.

## D idioms and review lessons

Learned from the review of the MySQL 8 work in mysql-native (mysql-d/mysql-native#288, 2026-11) and from the bugs fixed since in mysql-native, dbwire and the connectors. Bullets marked SDxxx adapt a rule of [camunda/safer-d](https://github.com/camunda/safer-d) to libraries that support frontend 2.097 on three compilers. All of these work on the minimum frontend 2.097; checked with LDC 1.27.1.

- **`BigInt` and bytes: never go through hex or decimal strings.**
  - Bytes to `BigInt`: `BigInt(false, bytes)` takes any finite range of unsigned integers, most significant first.
  - `BigInt` to words or bytes: `value.getDigit!uint(i)` or `getDigit!ulong(i)` for `i` below `uintLength` or `ulongLength`, least significant first. dbwire's `WideInt.fromBigInt` does this.
  - Modular exponentiation: `std.bigint.powmod`.
  - `powmod` and the `BigInt(bool, Range)` constructor are new in Phobos 2.094 (`getDigit` and `uintLength` exist in 2.093). That's fine at our 2.097 minimum; in a project with a lower one, check first. mysql-native supports 2.085 and needed a `static if (__traits(compiles, ...))` fallback (mysql-d/mysql-native#288).
  - `format("%x", bigint)` groups digits with `_` until Phobos 2.114 (dlang/phobos#11051).
- **Enums for protocol names.** For a fixed set of wire strings such as plugin names, use a `ubyte` enum whose members are spelled exactly like the wire names; the protocol's own spelling beats camelCase here.
  - `to!string` then gives the name to send. It returns the stored literal and doesn't allocate for a valid member, but it isn't `nothrow` or `@nogc`.
  - To parse untrusted input, loop over the members: `static foreach (m; __traits(allMembers, E)) if (name == m) return __traits(getMember, E, m);`. This is `nothrow @nogc` and compares the packet slice directly, with no `idup`. Don't use `to!E(name)`, which throws `ConvException` on unknown names.
  - Each name then appears once, instead of in a parse table and a format table that can drift apart.
  - With a `string`-based enum, `to!string` returns the member's identifier, not its value.
- **`final switch` over enums** (SD014). Switch over an enum value with a `final switch` and no `default:`; members that need no action get a case with an empty body. A new member then makes the compiler point at every switch that must handle it.
  - Only for values that are known members. A value outside the enum (decoded from the wire, or made by a cast) throws `SwitchError`, an `Error`, and in a `-release` build it is undefined behaviour: DMD 2.107 and LDC 1.36 halt with an illegal instruction, LDC 1.27.1 continues silently with a wrong result (checked 2026-11-28). Check a raw value before converting it: `foreach (m; EnumMembers!E) if (raw == m) return m;` (`std.traits`), or a range check when the members are contiguous.
- **Small idioms:**
  - Test byte vectors: `cast(const(ubyte)[]) std.conv.hexString!"0a1b..."` instead of hand-written hex decoding.
  - Strip leading zero bytes with `find!(b => b != 0)`.
  - Copy (`idup`) a slice only where it must outlive the buffer; an error message built inside `enforce` is lazy, so copying there is fine.
- **Integer arithmetic on lengths, counts and offsets** (SD010, SD011, SD020).
  - Unsigned subtraction wraps: `a - b` with `a < b` gives a huge `size_t`, which then passes a later length check. With lengths and offsets from the wire or from the caller, compare before subtracting. For overflow-checked arithmetic, druntime's `core.checkedint` (`addu`, `subu`, `mulu` with an overflow flag) exists in 2.097.
  - A narrowing `cast` (`cast(uint) len`, `cast(ubyte) x`) truncates silently, in `@safe` code too. When the value might not fit, check the range first, or use `std.conv.to!T`, which throws `ConvOverflowException`. Keep a bare `cast` for values whose range is proven, such as in hot paths, with a comment.
- **Function attributes** (`@safe`, `@trusted`, `pure`, `nothrow`, `@nogc`, `scope`). Sources: the D spec (function.html, attribute.html), the D blog's memory-safety series, and the D forum consensus. Behaviour checked with LDC 1.27.1 and 1.36 (2026-11-08).
  - **Inference.** Templates, `auto` functions, nested functions and lambdas infer `@safe`, `pure`, `nothrow` and `@nogc`. Other functions infer nothing, even when their body is visible.
    - Write the attributes on ordinary functions, public API first.
    - Leave them off templates. An attribute written on a template binds every instantiation (an `@safe` template rejects a `T` whose copy is `@system`).
    - Lock in what a template infers with an attributed unittest that instantiates it with plain types, e.g. `@safe pure nothrow @nogc unittest`.
  - **`@safe:` at module scope** covers everything after it, templates included; they still infer the other attributes. `pure`, `nothrow` and `@nogc` don't propagate into struct and class bodies.
  - **`@trusted` promises a safe interface.** For every argument a `@safe` caller can pass, the function must not corrupt memory or create an unsafe value, such as a dangling pointer or a `bool` other than 0 or 1. The compiler doesn't check the body.
    - Keep the trusted part as small as possible: trust the one `@system` call, e.g. `(() @trusted => v.get!T)()`, with a comment saying why it is safe.
    - A trusted lambda makes the enclosing function part of the review. Whatever the lambda relies on, such as a length checked a few lines earlier, must stay true when that function changes.
    - A `cast(ubyte[])` view of values without indirections is fine for reading. Writing arbitrary bytes into `bool` or enum values through such a view creates invalid values; normalize them before `@safe` code sees them.
  - **Never mark a template `@trusted` if its body copies, constructs or destroys a `T`.** The attribute hides `T`'s `@system` postblit, copy constructor or destructor. Checked: `V wrap(T)(ref T v) @trusted { T copy = v; ... }` compiles in `@safe` code for a struct with a `@system` postblit. Trust only the `@system` call inside, which lets inference catch `T`, or constrain `T` (`!hasIndirections!T`, `!hasElaborateCopyConstructor!T`).
  - **`nothrow`**: only `Error`s may escape.
    - Wrap calls that can't actually throw in `std.exception.assumeWontThrow`, or in `try ... catch (Exception e) assert(0, e.msg);`.
    - Never catch `Error` or `Throwable` to make code `nothrow` (see "No silent catches" below).
  - **`@nogc`** forbids `new`, array appending and concatenation, closures that escape, and `throw new`. Use it for leaf hot paths (codecs, parsers); error paths that throw stay outside it.
  - **`debug` statements** may break `pure`, `nothrow` and `@nogc`, which helps temporary logging. They compile only with `-debug`; don't leave them in committed code.
  - **`scope` and `return scope`** are checked only in `@safe` code compiled with `-preview=dip1000`, which is still not the default (D 2.113, August 2026).
    - Without that switch, `scope` is an unchecked promise. With it, callers may pass stack memory to a `scope` parameter, so a `@trusted` or `@system` function that keeps such a parameter has a memory bug.
    - dbwire and the four connectors are dip1000-clean on current compilers: CI runs their unit tests with `-preview=dip1000` on dmd-latest and ldc-latest (dbwire#50, clickhoused#71, postgresql-native#37, oracle-native#47, mssql-native#42). Older Phobos isn't: 2.097's `std.socket` has no `scope` annotations. Don't add `scope` speculatively.
- **No silent catches** (SD012). A `catch` that drops an exception (neither uses nor rethrows it; `collectException` too) has a comment saying why that is right.
  - Never catch `Throwable` or `Error` to carry on, and never turn an `Error` into an exception. An `Error` reports a bug or an exhausted resource, such as a failed assert, an out-of-bounds index, a `SwitchError` or a failed allocation; the program or the connection is then in a broken state, and druntime doesn't promise to run cleanup while it unwinds. ddbc's MySQL, ODBC and SQLite drivers did this until 0.16.1 (buggins/ddbc#269). hibernated's `findProperty` caught the `RangeError` of a failed map lookup to report a missing property (buggins/hibernated#147): look a key up with `in` instead.
  - The one exception: a test runner may catch `AssertError` to report the failed test and go on with the next one, as our integration harnesses do.
- **No `__gshared` in new code** (SD008). It shares a variable between threads without the type saying so, and `@safe` code can't touch it. Use `immutable` for data fixed at start-up (set in `shared static this()`), and `shared` with `core.atomic` or a lock for data that changes.
  - State that is only touched under a lock, or loaded once under one, may stay `__gshared` (dbwire's OpenSSL loader and TLS context cache, both behind `synchronized`), with a comment naming the lock.
  - `__gshared static this()` is not a process-wide constructor: like `static this()`, it runs again in every new thread (checked with LDC 1.27.1 and 1.36). Use `shared static this()`. ddbc's drivers registered themselves this way until 0.16.1 (buggins/ddbc#269).
- **No conditional members that change a layout.** A class, struct or interface must not get a field, a virtual method (one that takes a vtable slot: a public or protected method of a non-final class, an `override`, or an interface method) or an interface under a `version` or `debug` condition that the code importing the package may compile with differently: `version (unittest)`, `debug`, `version (assert)` (`-release`), `D_Coverage`, `Have_*`, or any version set through `versions`/`dflags`.
  - dub compiles each package with its own flags, and `dub test` adds `-unittest` to the root package only, so the library and the code importing it would disagree on the layout.
  - LDC 1.27–1.31 allocates a class from the library's size but copies the initializer of the size its own compilation sees: a heap overflow on every `new` (dbwire#84, `TlsTransport.readsThatSent`, found through mysql-native's TLS CI). DMD and newer LDC take the size from one place, so the bug stays hidden there.
  - Non-virtual (`private`, `package`, `final`) methods and static members are fine. Test-only helpers go in module-level `version (unittest)` blocks, and tests observe behaviour from outside (e.g. through a wrapping transport) instead of through counters in the class.
- **Test-only imports stay in the tests** (SD024). A one-line `version (unittest) import ...;` at module level is in scope for all of the module, but only when compiling tests: if ordinary code comes to rely on it, the tests still build and pass while the library build fails. Import inside the `unittest` block or the test helper that needs it instead.
  - Imports inside a module-level `version (unittest) { ... }` block of test helpers are fine when only those helpers use them: our CI also builds every package without `-unittest`, which catches any other use.
  - A module that is test-only from its first line (`version (unittest):`) is exempt.
- **Destructors the GC may run.** A class destructor runs in a GC finalizer, and so does the destructor of a struct that ends up inside a GC-allocated object (an RAII handle such as `PooledConnection` kept in a user's class). The GC finalizes in any order (at exit, everything that is left) and doesn't allow allocating or locking there.
  - Such a destructor must not touch other GC-managed objects (they may already be finalized), take locks, allocate or throw.
  - When the cleanup needs any of that, start with `if (GC.inFinalizer) return;` (`core.memory`) and document that the resource then stays held, so users release it explicitly.
  - Fixed in every package (dbwire#79 `PoolLease`; clickhoused#81, postgresql-native#46, oracle-native#57, mssql-native#54 `PooledConnection` in a collected object).
- **Public API in minor and patch releases.** A new abstract method in a public class, or a method added to a public interface, breaks every implementation outside the package (wrappers, test doubles).
  - In a release that promises compatibility, give the method a concrete default in the base class, as hibernated 0.8.1 did for `Query.setTimeout` (buggins/hibernated#141). Even that breaks a subclass that already declares a method with the same name and signature (an override without `override`), so choose a name users are unlikely to have taken.
  - An interface can't get a default (only `final` methods): add the method to a new derived interface, or make a breaking release and say so in the release notes.
- **Changes to someone else's code: keep the diff small.** Keep the existing structure, and change the input instead of the cases. For example, when MySQL 8.4 inserted a `Language` column after `Type` in `SHOW PROCEDURE STATUS` (5.7, 8.0 and MariaDB don't have it; the manual doesn't list it), the fix kept the old switch on column numbers: skip column 3 when there are 12 columns, and shift the later indexes down by one.
  - Run the project's full CI on your fork after every push, review fixes included: open a draft PR inside the fork, then close it and delete its branch. mysql-native's Builds workflow tests dmd 2.085–2.093; a review fix that used Phobos 2.094 features broke them unnoticed for days.
- **Debugging heap corruption** (a crash inside the runtime, e.g. in `_d_newitemU`, `_aaGetX` or the GC):
  - Find the clobbered word and put a hardware watchpoint on it in gdb (`watch -l *(void**)0x...`); the stop shows the code that writes it.
  - For a class, compare `__traits(classInstanceSize, C)` with `typeid(C).initializer.length` in the same build. A difference means the compilations disagree on the layout (see above). This found dbwire#84 in minutes.
- **Tests of blocking behaviour must fail, not hang, when the feature breaks.** A test of a timeout, a cancel or a wait needs a slow operation that ends on its own (a query that finishes within about 20 seconds), or a watchdog that stops it after a deadline (a cancel from another thread).
  - Check every new test by removing the fix: it must fail, within a bounded time.
  - Example: with the timeout call removed, hibernated's query timeout test ran for minutes on SQLite until a watchdog cancel was added; on MySQL, which can't cancel, the slow query itself had to end on its own, after about 20 seconds (buggins/hibernated#141).
- **Check facts before writing them down.** Verify server behaviour on the real servers, since manuals lag behind. Take CI failure reasons from the job logs, not from memory. A wrong reason in a commit message had to be corrected during that review. A compiler's frontend version isn't its own version number: GDC 11 has frontend 2.076 and GDC 12 has 2.100 (LDC 1.24 is 2.094, LDC 1.27 is 2.097); check before naming a compiler as supported.
- **CI facts (November 2026):**
  - GitHub retired the `ubuntu-20.04` runners. When a matrix tests old compilers, pin a concrete image instead of `ubuntu-latest`, and prefer the oldest one still offered: `ubuntu-22.04` today (likely until mid-2027). The mysql-native reviewers asked for that as the most conservative choice, and old compilers down to dmd 2.097 / ldc 1.27 pass on it.
  - `macos-latest` is macOS 26 on arm64. There:
    - `setup-dlang` installs no DMD;
    - `setup-dlang@v1` requests `ldc2-1.28.1-osx-aarch64.tar.xz`, while LDC names the file `osx-arm64`, so the download fails with a 404.
    - A job cancelled before any step ran, with the annotation "The job was not acquired by Runner of type hosted even after multiple attempts", means GitHub had no free arm64 runner ("capacity constraints"). It isn't a failure: re-run the job.
  - `macos-15-intel` runs dmd-latest, dmd 2.098.1 and LDC 1.28.1. On macOS 15, even Intel, the dmd 2.101.2 binary doesn't run and LDC 1.31.0's dub crashes (SIGSEGV).
  - With `setup-dlang@v2.0.0`, programs built by LDC 1.30, 1.35 or 1.40.1 crash (segfault, even hello world) on `macos-latest`, `macos-15` and `macos-15-intel`. LDC 1.41.0 is the oldest that works there, so our CI tests ldc-latest and 1.41.0 on macOS, and the older LDCs on Linux.
  - `WebFreak001/dub-upgrade@v0.1.1` uses GitHub's retired cache service ("getCacheEntry failed"); v0.2.0 works.
  - A job that stops while fetching dependencies with "Failed to download package X from https://code.dlang.org/..." hit a registry outage, not a failure: re-run the job (buggins/hibernated#142).
  - A job that stops in the step installing DMD with "HTTPError: Unexpected HTTP response: 521" (or 522) hit an outage of downloads.dlang.org while setup-dlang verified the download: re-run the job once the site answers (2026-11-28).
