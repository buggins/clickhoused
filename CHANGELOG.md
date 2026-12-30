# Changelog

All notable changes to this project are documented here. The project follows [Semantic Versioning](https://semver.org); the README says what is stable.

## Unreleased

## 1.1.0 — 2026-12-30

Two new ways to work with queries: D values as parameters, and rows without a struct. Everything from 1.0 works as
before.

### Added

- Typed query parameters: `query`, `query!T`, `queryRow!T`, `queryValue!T` and `exec` take D values for `{name:Type}`
  placeholders, `conn.query(sql, parameters("id", 42, "since", time))`. Each value is converted to the placeholder's
  type by the same rules as in an insert, and one that doesn't fit is refused before anything is sent. Parameters as
  text (`string[string]`) work as before (#119).
- Rows without a struct: `foreach (row; conn.query(sql).rows)` with `row["name"].get!long`, `row[0]`, `isNull`,
  `toString` and `row.cells` (#124).

## 1.0.0 — 2026-12-30

The first stable release: no release within 1.x breaks the stable API (README,
"API stability"). It brings two security fixes from dbwire 1.0.0, so upgrading
is recommended.

### Changed

- Requires dbwire `~>1.0`.
- An `@` in the database name or a parameter's name of a connection string must be percent-encoded: write
  `clickhouse://host/a%40b`, not `clickhouse://host/a@b`. In a parameter's value it still needs no encoding
  (buggins/dbwire#126).

### Fixed

- Errors about a connection string no longer show a password with an unescaped `/` or `?`. A string such as
  `clickhouse://user:12/34@host/db` is refused; it was read as host `user`, port 12, so the client tried to connect to
  the wrong host (buggins/dbwire#126).
- A secure connection without a server name to verify is refused. With an empty host and no `tls.serverName`, which
  only options set in code can have, any certificate of a trusted CA was accepted (buggins/dbwire#127).

### Upgrading

- A dependency such as `~>0.9.7` doesn't accept 1.0: change it to `~>1.0`. Other packages of the project that use
  clickhoused or dbwire must accept 1.0 too. ddbc 0.x releases that require clickhoused `~>0.9` don't, so wait for a
  ddbc release on clickhoused 1.0 if you use both.

## 0.9.7 — 2026-12-30

Release candidate for 1.0: `escapeParameter` for query parameters (#93), and
the README says what 1.0 promises to keep stable (#110).

### Added

- `escapeParameter(text)`: escapes text for a `String`, `Enum` or `JSON` query parameter. The server reads such a
  parameter as escaped text, so a backslash, tab or newline in it changed the value or failed (code 457; 117 for
  JSON). The docs of `query` and the README now say which form parameter values have (#93).

### Documentation

- The README has a section "API stability": semantic versioning from 1.0, the supported compilers and servers, and
  what is stable or internal (#110). Internal modules and symbols say so in their documentation (#111).

## 0.9.6 — 2026-12-04

The pool drops connections the server closed while they were idle
(dbwire's `IdleCheck`, #104); dbwire 0.9.13.

### Fixed

- The pool no longer hands out a connection the server closed while it was idle
  (`idle_connection_timeout`, a restart, a dropped connection), which failed the borrower's first query unless it
  had been idle longer than `pool_ping_after_idle`. `Connection.idleConnectionAlive()` implements dbwire's
  `IdleCheck` (buggins/dbwire#102): the server sends nothing to an idle connection, so any data or the end of the
  stream closes the connection, and the pool opens another one. The check doesn't wait for the server (#104, PR #105).

### Changed

- Requires dbwire `~>0.9.13`: its vibe.d transport reports the end of the stream to the check
  (buggins/dbwire#120).

## 0.9.5 — 2026-11-26

A cancelled query no longer looks complete: `QueryResult.cancelled`; dbwire
0.9.10.

### Added

- `QueryResult.cancelled` and `QueryStats.cancelled` (also in the statistics
  `exec` returns): whether a cancel (`Connection.cancel`, `QueryResult.close`)
  cut the query short. The server answers a cancel with a normal end of the
  result, so a cancelled result looked complete (#94). A cancel that reaches
  the server after the query has finished leaves it false: such a query ends
  with its profiling summary, a cancelled one without. Statements that never
  get a summary (DDL, `INSERT ... SELECT`) count as cancelled after any
  cancel.

### Fixed

- Inserts over TLS: the check for the server's packets between blocks missed
  records already received; fixed in dbwire `~>0.9.10` (buggins/dbwire#103).

## 0.9.4 — 2026-11-23

`io` and `io_mode` given together: the modes are compared, not the text, with
dbwire's shared check; dbwire 0.9.9.

### Fixed

- `io` and `io_mode` given together: the modes are compared, not the text, so
  `io=auto&io_mode=auto_` is accepted, and an invalid value is reported as such
  (`io=fibers&io_mode=phobos`: "Invalid value 'fibers' for 'io'"), not as a
  conflict. The check is dbwire's `checkIoModeKeys` (buggins/dbwire#95), shared
  by all connectors (#89). Requires dbwire 0.9.9.

## 0.9.3 — 2026-11-18

The I/O mode option is also accepted as `io_mode`, its main name in all
connectors; dbwire 0.9.8.

### Added

- The I/O mode option can also be given as `io_mode`, its main name in all
  connectors (buggins/dbwire#83, #85); `io` stays as the short form. `io_mode` was
  sent to the server as a setting until now (ClickHouse has no such setting).
  Giving both with different values is an error. Requires dbwire 0.9.8.

## 0.9.2 — 2026-11-12

dbwire 0.9.6: a `PooledConnection` collected by the garbage collector no
longer crashes.

### Fixed

- dbwire 0.9.6 (#81): a `PooledConnection` finalized by the GC (a field of an
  object nobody references) no longer returns its connection from the
  finalizer, which called into a pool that may be finalized already (at exit:
  a segfault). The connection stays checked out; call `release` before
  dropping an object that holds one (dbwire#79).

## 0.9.1 — 2026-11-10

The second 0.9.x release candidate: the fixes and improvements from a code review (robustness and thread safety #69, performance #70, attributes, D idioms and dip1000 #71, float text #75) and dbwire 0.9 (#67, #77).

### Changed
- `ConnectionOptions` (#71):
  - `yield_between_blocks` also accepts `1`/`0` like the other flags, in any case as before;
  - `zstdLevel` (`zstd_level`) must be 1 to 22, checked when connecting;
  - a `Connection` keeps its own copy of `settings`, so later changes to the caller's array don't reach it.
- `appendVariant` takes the `Variant` by `ref const` and is `@safe` (#71); an overload for temporaries remains.
- `zstdCompress` failures are a `ClientException` (a local failure), no longer a `ProtocolException` (#71).
- An exception thrown by `onProgress`, `onProfileEvents` or `onLog` closes the connection; this is now documented (#71).
- dbwire 0.9 (`~>0.9.1`, #67, #75). It brings:
  - the shortest float digits (`shortestDigits`) behind the float text, moved from clickhoused (#75): the same text, one allocation fewer per value;
  - faster charset conversions;
  - fewer allocations in `Decimal.toString` (`DecimalColumn.getString`) and none in `Decimal.toHash`;
  - a correctly rounded `Decimal.toDouble` (`DecimalColumn.getDouble`);
  - no leaked OpenSSL context when certificates or keys fail to load;
  - the next host tried when a socket can't be created;
  - builds with `-preview=dip1000`.
- dbwire `~>0.9.3` (#77): String values whose announced length is above 1 MiB are read as the data arrives, so a server (or anything in between) can't make the client allocate a length it never sends; float text 4 to 5 times faster outside about 1e-20…1e35, without allocating; float text laid out by dbwire's `formatDigits` (the same text, about 15% faster with fewer allocations in `getString` of `Float64`); a `?password=` in a DSN is masked in error messages.
- `ConnectionOptions.connectTimeout` (`connect_timeout` in a DSN): `Duration.zero` (`0`) now means no limit. It used to fail at once.
- `Connection.cancel` (#69) is now kept apart from the client's own packets by a lock. A cancel made while the query is still being sent goes out right after it, instead of inside it. A late cancel no longer reaches the server during the next query, where it silently emptied or truncated that query's result.
- New limits on what the server can send (#69):
  - nested types up to `maxTypeDepth` (100) levels;
  - nested exceptions up to `maxNestedExceptions` (64);
  - JSON text up to the server's own nesting (1001 levels, `maxJsonDepth`);
  - `FixedString(N)` up to the server's `N` limit (16 MB).

### Fixed
- `Connection.insert(table, block)`: when the block is refused and ending the insert fails as well, the block's error is reported first, with the second one chained to it (#71).
- Builds with `-preview=dip1000` (#71; checked in CI with dmd-latest and ldc-latest).
- **Crashes from server data (#69):**
  - deep type names, nested exceptions and deeply nested JSON overflowed the stack;
  - `LowCardinality(Nullable)` without an argument threw a `RangeError`;
  - a huge `FixedString(N)` desynchronized the stream or threw `OutOfMemoryError`.
- **Connection state (#69):**
  - a value that doesn't convert in the middle of a `query!T` result left the connection busy;
  - `query`, `beginInsert` and `ping` set the busy state only after writing, so another task (fiber mode) could start a query meanwhile;
  - `QueryResult.close` and `drain` threw on a connection already closed by an error;
  - `QueryResult.front`/`popFront` fetched inside an `assert`, so with `-release` `front` returned null unless `empty` was called first.
- **Smaller fixes (#69):**
  - `Inserter.addRow` with `std.variant.Variant` values didn't compile;
  - JSON text with a number beyond `double` threw `ConvException`; it is now a `ClientException`;
  - float columns' `getLong`/`getUlong` accepted 2^63 and 2^64 on arm64;
  - LZ4 frames: the declared sizes are checked against the data before memory is allocated for them;
  - enum types with repeated labels or values are rejected;
  - `VariantColumn.appendTo` with a bad index threw a `RangeError`;
  - `Time64` text of the most negative value is correct.

### Performance
- **Decoding (#70):**
  - `LowCardinality(String)` copies strings straight from the dictionary: about 1.8× faster;
  - `IPv6`, `FixedString`, `Decimal` and the wide integers no longer zero-fill arrays they overwrite right away: 25–33% faster.
- **Per query and per row (#70):**
  - the client info's OS user and host name are looked up once per thread, not for every query;
  - IPv6 text is built in one allocation instead of about ten;
  - `Array`, `Tuple` and `Map` text is built without a temporary string per element.
- **Inserts (#70):**
  - `Inserter.flush` no longer re-checks its own blocks against the header;
  - Decimal appends no longer format and re-parse the negative limit;
  - Variant appends no longer allocate;
  - Dynamic appends parse a type name only when it is new to the column.

## 0.9.0 — 2026-11-07

The first 0.9.x release candidate before 1.0: the API may still change in 0.9.x, and 1.0 follows once it has settled. clickhoused now builds on [dbwire](https://github.com/buggins/dbwire) 0.8, the pure-D package it shares with postgresql-native, oracle-native and mssql-native; the old module paths keep working, but two changes are breaking (`ClickHouseException` and `Decimal.scale`, below). Still no C dependencies at build time.

### Changed
- **clickhoused now builds on [dbwire](https://github.com/buggins/dbwire)** (#59), a pure-D package (same author and license) with the parts that are not ClickHouse-specific, shared with the SQL Server, Oracle and PostgreSQL connectors (mssql-native, oracle-native, postgresql-native). Dependencies: `dbwire:types`, `dbwire:io`, `dbwire:tls`, `dbwire:client` 0.8 (`~>0.8.0`, #63), the same as postgresql-native 0.5; still no C dependencies, and vibe-core stays optional. Decoding and encoding run as fast as before (benchmarks compared with alternating runs).
  - Moved to dbwire: the I/O layer (`clickhoused.io.transport`, `backend`, `phobos`, `vibecore`, `mock`, `openssl`, `tls` → `dbwire.io.*`, `dbwire.tls.*`), `BufferedReader`/`BufferedWriter` (`dbwire.io.buffer`; the ClickHouse encodings `readUVarInt`, `readString`, `readBytes`, `writeUVarInt`, `writeString` stay in `clickhoused.io.buffer` as free functions with the same call syntax), `Int128`…`UInt256` and `Decimal` (`dbwire.types.*`; the column classes stay), `resolveTimeZone`, `HostPort`/`HostSelection`, `PoolOptions`, DSN parsing, the failover loop and the pool logic (`dbwire.client.*`). The old modules re-export the moved symbols, so existing imports keep working through 0.9.x; `import clickhoused;` gives the same names as before.
  - `ConnectionPool` and `PooledConnection` keep their API, now over `dbwire.client.pool.PoolCore`; `Connection` implements `dbwire.client.pool.Poolable`.
  - **Breaking:** `ClickHouseException` is now an alias of `dbwire.exception.DbException`, the base of `ClientException`, `ConnectionException`, `ProtocolException` (now dbwire's) and `ServerException`; `catch (ClickHouseException)` still catches all of them.
  - **Breaking:** `Decimal.scale` is an `int` and may be negative (a power of ten, for values such as Oracle `NUMBER`s); decimals gain `RoundingMode` for parsing, `fromDouble` and `rescaled` (the default, `towardZero`, truncates as before), `toLong`, `fromLong`, `fromBigInt`, `precision` and `normalized`. `Decimal.fromDouble` now converts the exact binary value (it used to format 17 digits first). `Decimal(P, S)` columns accept decimals of any scale (rescaled to the column's).
  - Time zones (dbwire 0.7, buggins/dbwire#33): `resolveTimeZone` reads the tz database's TZif files itself, so `DateTime` and `DateTime64` values with a time zone follow the tz database's rules everywhere: the local mean time before a zone's first transition (e.g. Asia/Kathmandu before 1920) and daylight saving time after 2037. `TZDIR` names another tz database, also on Windows.
  - The test switches of the TLS unit tests (now in dbwire) are `DBWIRE_REQUIRE_OPENSSL` and `DBWIRE_TLS_PUBLIC_HOST`.
- API cleanup ahead of 0.9 (#55): `quoteIdentifier` moved to `clickhoused.literal` (next to `formatLiteral`), `appendValue` and `appendVariant` to `clickhoused.mapping` (next to `readValue`). Code that imports `clickhoused` sees no change, and `clickhoused.insert` still re-exports them. `Inserter.newBlock` is no longer public, and `dynamicTypeOf` is internal.

### Fixed
- `readValue!Decimal` (and struct mapping, `query!T`) kept the scale of `Decimal(P, S)` columns but not inside `Nullable` or `LowCardinality`: `12.3400` in a `Nullable(Decimal(30, 4))` column read as `12.34` (#61).
- In fiber mode on Windows, `Transport.dataAvailable` (used by `Inserter` to process server packets between blocks) could lose received data, breaking the connection: an eventcore bug in its Windows driver, worked around in dbwire (#59).

### Added
- Benchmarks: a server suite (#53), `dub run :bench -b release -- --suite server`, with SELECTs, INSERTs and round trips against a real server, compared with `clickhouse-client` (`bench/server-reference.sh`); results in `doc/benchmarks.md`.
- Documented `INSERT ... SELECT ... FROM input('structure') FORMAT Native` through `Connection.beginInsert`, which transforms the rows on the server while inserting them (#55); the query must end with `FORMAT Native`.

## 0.6.0 — 2026-11-01

Performance (milestone M9): six speed-ups found with a new benchmark suite, without breaking changes (the only API addition is `WideIntColumn.appendWide`). On the benchmark machine a SELECT of typical columns decodes about 4–5 times faster (with LZ4 compression about 6 times), row-by-row inserts and `query!T` about 3 times. Numbers and method: `doc/benchmarks.md`.

### Added
- Benchmarks (#36, #38): the `:bench` dub subpackage (`dub run :bench -b release`), offline cases for decoding and encoding every column type, compression, and the query and insert paths over a scripted connection; results in `doc/benchmarks.md`. Not built by default.

### Changed
- **LZ4 is much faster** (#40): decompression about 6–7 times (about 4 GB/s on the benchmark machine), compression about 2 times. SELECTs with `compression = lz4` read up to twice as fast. Same API and the same checks of malformed input. Benchmarks: `dub run :bench -b release`, results in `doc/benchmarks.md`.
- **String columns decode 2.5–5 times faster** (#42), and so do `Array(String)`, `Map` keys, `Nullable(String)`, `Tuple`/`Variant`/`Dynamic` strings and `JSON`: values are read into shared buffers instead of one allocation each. A SELECT of typical columns runs about 4 times faster. `StringColumn.data` is still a `string[]`; a value kept alive keeps its shared buffer (up to 64 KB) alive.
- **`Bool`, `UUID`, NULL maps and `Float64` decode much faster** (#44): `Bool` values and the NULL flags of `Nullable` columns are read and written in one piece (decoding `Nullable(Int64)` about 80 times, `Bool` hundreds of times faster), `UUID` columns are converted in place (about 35 times faster to decode, 10 times to encode), and fixed-width columns no longer fill new elements before reading them (`Float64` about 8 times faster). A `Bool` or NULL flag byte other than 0 reads as `true`, as before.
- **Row-by-row inserts are about 3 times faster** (#46): `Inserter.addRow`, `addStruct` and `Connection.insert(table, structs)` reach about 20 million rows/s on the benchmark machine. The column append methods (`appendLong`, `appendString`, ...) write into a spare buffer instead of `data ~= value`; decoding `LowCardinality` columns, which appends every value, is about 2 times faster too. New `WideIntColumn.appendWide`. Appending to a column's `data` directly still works, but mixing it with the append methods on one column copies the values at each switch.
- **`query!T` is about 3 times faster** (#48): fields whose column has exactly the matching type (`long` and `Int64`, `string` and `String`, `SysTime` and `DateTime64`, ...) are read straight from the column; other fields convert as before. Date-time values in a timezone other than UTC are read about 2 times faster (the timezone is no longer looked up per cell).
- **Float text is about 10–20 times faster** (#50): `getString` of `Float32`/`Float64` values (also inside arrays, tuples and maps, and through ddbc) uses 128-bit integers for the exact shortest-digit search when they suffice, instead of `BigInt`, and allocates about 90 instead of 3,000 bytes per value. The text is unchanged.

## 0.5.0 — 2026-11-01

Variant, Dynamic and JSON (#29–#31, from the split of #9) and Nested (#22): with this release every column type of tracking issue #10 is supported. New types use the client-friendly native forms that recent servers offer, requested automatically (`ConnectionOptions.simpleNativeFormats`).

### Added
- **`Nested(...)` columns kept whole** (#22): with `flatten_nested = 0` a Nested column keeps its type `Nested(a T, b U)` and is read and written as an array of named tuples (on the wire it is exactly `Array(Tuple(a T, b U))`), so it maps to arrays of structs. With the default `flatten_nested = 1` the server splits it into the `Array` columns `n.a`, `n.b`, which already worked; struct fields map to them with `@column("n.a")`, and the server rejects rows whose arrays differ in length.
- **`Variant(T1, ..., Tn)`** (#29): `VariantColumn` keeps the discriminators and one column per alternative, as on the wire; getters and text go to the held value (`[1,'a',NULL]` inside arrays), and NULL is a row without a value. Appends choose the alternative from the kind of value (`appendLong` the first integer alternative it fits in, `appendString` a string alternative, else the first one that parses the text; `1` and `'1'` in text lists go to different alternatives); `appendTo` chooses explicitly. Arrays, structs, `Decimal`, `IPv4` and other values go to the alternative that takes them.
- **`Geometry`**, the Variant of the geo types (newer servers), and the **`MultiPoint`** geo type (`Array(Point)`).
- `std.variant.Variant` maps to any column in struct mapping, `readValue` and inserts (`appendVariant`): the value of `getVariant`, NULL as an empty `Variant`. `readValue` reads a Variant cell as the D type of its held value.

- **`Dynamic`** (#30): `DynamicColumn` keeps the values as a `VariantColumn` whose alternatives are the types of the block; `dynamicTypeName(row)` is the server's `dynamicType()`. On servers 25.6 and newer the connection asks for the flattened form (`output_format_native_use_flattened_dynamic_and_json_serialization`), so every value is readable; older servers (or `simpleNativeFormats = false`) send the V1 form, where values beyond `max_types` are binary-encoded: they can be copied to another table but reading one throws. Values are written in the V1 form, which every server accepts. Appends infer the type as the server does for inserted text (`Int64`, `UInt64`, `Float64`, `Bool`, `String`, `Date`/`Date32`, `DateTime`/`DateTime64(9)`, `UUID`); `appendValue` derives it from the D type (`Array(...)`, `Map(...)`, a named `Tuple` for a struct, `Decimal(P, S)`, `IPv4`, ...); `appendTyped` takes it explicitly.
- **`JSON`** (#31), as text: `JsonColumn` holds one JSON text per row, as the server's `toString()` writes it; inside arrays and tuples it is quoted like a string. On servers 24.10 and newer the connection asks for JSON as text (`output_format_native_write_json_as_string`), and the server accepts the same text on insert; reading the server's internal form (older servers, or the option off) fails with a clear `ClientException`. Appended text must be a JSON object and is checked with `std.json` first, because the server closes the connection when it can't parse the JSON of an insert. `std.json.JSONValue` maps to JSON columns (and JSON text in any column), also inside Variant and Dynamic. JSON type parameters (typed paths, `SKIP`, ...) are accepted and kept as text.
- `ConnectionOptions.simpleNativeFormats` (DSN `simple_native_formats`, default on): request the client-friendly native forms of new types from servers that have them (JSON as text from 24.10, flattened Dynamic from 25.6).
- The type parser accepts named parameters such as `max_types=2`.

### Changed
- `Connection.query!T`, `queryRow!T`, `queryValue!T`, `insert` and `RowRange` infer their attributes instead of being marked `@safe`, so structs with a `std.variant.Variant` field (whose copying is `@system`) work; for other structs they are still `@safe`. `appendValue` takes its value by `auto ref`.

## 0.4.0 — 2026-11-01

More column types (#19–#21 from the split of #8; tracking issue #10) and exact float text.

### Added
- **Geo types** (#19): `Point`, `Ring`, `LineString`, `MultiLineString`, `Polygon` and `MultiPolygon` are read and written as the Tuple and Array columns they are aliases of, keeping their type names. The `GeoPoint` value type maps to `Point`; arrays of it to the other geo types. `formatLiteral` writes `GeoPoint` as `CAST((x, y) AS Point)`.
- **`BFloat16`** (#20): `BFloat16Column` keeps the raw 16-bit values and reads them as `float`. Appended numbers are truncated to their upper 16 bits, exactly as the server converts them (it does not round to nearest). Maps to `float` in struct mapping and `readValue`. The type exists on newer servers (not on 23.8).
- **`Time` and `Time64(p)`** (#21): `TimeColumn` (seconds) and `Time64Column` (ticks of 10^-p seconds) keep the raw values; `getString` gives the server's text (`-01:01:01`, `999:59:59.999999`). The values are signed spans up to ±999:59:59, so they map to `core.time.Duration`; `std.datetime.TimeOfDay` works for values from 00:00:00 to 23:59:59. The types exist since ClickHouse 25.6; before 25.12 they need the `enable_time_time64_type` setting.
- New `Column` methods `getDuration` and `appendDuration` (for `Time` and `Time64`; passed on by `Nullable` and `LowCardinality`). Other columns throw `ClientException`, as for the other typed getters.

### Fixed
- `getString` of `Float32` and `Float64` values now gives the server's text (#24): the shortest decimal that reads back as the same value, in plain notation for decimal exponents from -6 to 21 and `1e21`-style otherwise. Before, it kept only 6 significant digits (`9.99922e+09` instead of `9999221000`), also inside arrays, tuples and maps.

## 0.3.0 — 2026-10-31

Composite and extended column types (tracking issue #10).

### Added
- **`Array(T)`** for all supported element types, nested arrays and `Array(Nullable(T))` (#1). `ArrayColumn` keeps the offsets and the element column as on the wire; `getString` matches the server's `toString()`.
- D arrays map to `Array` columns in struct mapping, `readValue`, `Inserter.addRow`/`addStruct` and `Connection.insert` (`long[]`, `string[][]`, `Nullable!int[]`, ...). Array text such as `[1, 2]` or `['a', NULL]` is accepted too.
- **Native `LowCardinality(T)`** (#2), including `LowCardinality(Nullable(T))` and LowCardinality inside arrays: dictionary-encoded on the wire in both directions, decoded into a plain column of type `T` (`LowCardinalityColumn.values`). The client no longer sends `low_cardinality_allow_in_native_format=0`, which made the server convert such columns.
- **`Int128`, `UInt128`, `Int256`, `UInt256`** (#4): value types that hold the numbers exactly as stored, with comparison and conversions to and from decimal text, `long`/`ulong`, `double`, `std.bigint.BigInt`, and `std.int128.Int128` on D frontends 2.100+. `std.bigint.BigInt` also maps to any integer column. `formatLiteral` writes them as `toInt128('…')` etc., because ClickHouse reads plain literals beyond 64 bits as `Float64`.
- **`Decimal(P, S)`** (#3), also as `Decimal32(S)`…`Decimal256(S)`: columns keep the scaled integers as on the wire (`int`, `long`, `Int128`, `Int256`). The `Decimal` value type holds a number exactly with its scale: text (`toString` as the server prints it, `toFixedString` with all digits), `double`, rescaling, numeric comparison; `unscaled.toBigInt()` for arithmetic. Text and doubles with more digits than the scale are truncated towards zero, as the server does; values beyond the precision are rejected. `formatLiteral` writes `toDecimal256('…', S)`.
- **`IPv4` and `IPv6`** (#5): columns and value types. `IPv4.value` is the address as a number (as in `std.socket.InternetAddress`), `IPv6.bytes` the 16 bytes in network order (as in `Internet6Address`). Text exactly as the server prints it (IPv6 zero compression, dotted IPv4-mapped and -compatible tails); IPv4 text given for IPv6 is stored IPv4-mapped, as the server does. `formatLiteral` writes `toIPv4('…')`/`toIPv6('…')`.
- **`Tuple(...)`** (#6), including named tuples: `TupleColumn` with one column per element, element access by index or name, text as the server prints it (`(1,'a')`), and tuple text in appends. D structs and `std.typecons.Tuple` map to tuple columns, in struct fields too: by element name when the tuple is named and has every field, otherwise by position. `formatLiteral` writes `std.typecons.Tuple` as `tuple(…)`.
- **`Map(K, V)`** (#7): `MapColumn`, kept as `Array(Tuple(K, V))` as on the wire (`entries`, `keys`, `values`), so LowCardinality keys and nested maps work. Text as the server prints it (`{'a':1,'b':2}`), map text in appends. `V[K]` associative arrays map to Map columns, and arrays of `Tuple!(K, V)` keep the order and repeated keys. `formatLiteral` writes associative arrays as `map(…)`.
- New `Column` methods: `getQuotedString` (a value as ClickHouse writes it inside an array), `appendFrom` (copies a value between columns of the same type), `readStatePrefix`/`writeStatePrefix` (per-column serialization state).

### Changed
- `LowCardinality(T)` columns now arrive with their real type name (`LowCardinality(String)`, not `String`) as a `LowCardinalityColumn`. `Block.column!StringColumn("name")` and the other typed accessors still work: for such a column they return the decoded values. Code that casts `block.columns[i]` directly to the plain column class needs `LowCardinalityColumn.values`.

## 0.2.0 — 2026-10-31

### Added
- **TLS** in thread and fiber mode: `ConnectionOptions.secure` and `tls` (`TlsOptions`), or `secure=true` in the connection string, with `skip_verify`, `tls_ca_file`, `tls_cert_file`, `tls_key_file` and `tls_server_name`. The server certificate and host name are verified by default (TLS 1.2 or newer); client certificates allow certificate-based login.
- OpenSSL 1.1.1 or 3.x is loaded at run time when the first secure connection is made, so builds without TLS don't need it and `dub.json` needs no change. `loadOpenSsl` loads it early or from specific files; `openSslLibrary` tells which file was loaded.
- Trusted certificates come from the system: OpenSSL's default store, plus the Windows certificate store on Windows. macOS needs Homebrew's `openssl@3`.
- `Connection.tlsVersion`.
- CI runs the whole integration suite over TLS against every tested ClickHouse version (23.8 to latest), in thread and fiber mode.

### Changed
- `ConnectionOptions.port` and `HostPort.port` default to 0, meaning 9000, or 9440 with TLS. A connection string without a port gives 0 too. `Connection.host` reports the port actually used.

## 0.1.2 — 2026-10-29

### Changed
- The optional vibe-core dependency now accepts vibe-core **1.22 and newer** (`>=1.22.0 <3.0.0`), not only 2.x. A project that pins vibe-core 1.x (such as ddbc's example) failed to resolve its dependencies as soon as clickhoused was in its dependency graph, even without using it.
- CI runs the vibe.d integration tests against vibe-core 1.22.6 too (`:integration-tests-vibe1`).

## 0.1.1 — 2026-10-29

### Changed
- The minimum D frontend is now **2.097** (DMD 2.097+, LDC 1.27+, GDC 12+), the same as ddbc, instead of 2.105. This lets ddbc offer a ClickHouse driver without raising its own minimum compiler.
- Logging falls back to `std.experimental.logger` on compilers without `std.logger`.

## 0.1.0 — 2026-10-29

First public release.

### Protocol and I/O
- Native TCP protocol (revision 54460), supporting ClickHouse 23.8 and newer.
- Thread mode (blocking Phobos sockets) and vibe.d fiber mode (vibe-core sockets), selected automatically: fiber mode inside vibe.d tasks. vibe-core is an optional dependency.
- Connect, send and receive timeouts; query cancellation, also from another thread or task.
- LZ4 network compression in pure D; optional ZSTD via the system library (`zstd` dub configuration). Compressed blocks are verified with CityHash v1.0.2 checksums.

### Queries and inserts
- Streaming query results (`Connection.query`), `exec` for statements, server-side query parameters, per-connection and per-query settings.
- Progress, profile events and server log callbacks; query statistics.
- Streaming INSERT (`Connection.beginInsert` / `Inserter`) with automatic batching, and `Connection.insert` for blocks and structs.
- Struct mapping with `@column` and `@ignore`: `query!T`, `queryRow!T`, `queryValue!T`, inserting ranges of structs.
- `formatLiteral` for SQL literals; `quoteIdentifier`.

### Types
- `(U)Int8`–`(U)Int64`, `Float32`, `Float64`, `Bool`, `String`, `FixedString(N)`, `Date`, `Date32`, `DateTime[(tz)]`, `DateTime64(p[, tz])`, `UUID`, `Enum8`, `Enum16`, `Nullable(T)`.
- `LowCardinality(T)` columns are received as `T`.
- Typed per-cell getters and appenders with range-checked conversions on every column.

### Connections
- Connection strings (`clickhouse://user:pass@host1,host2/db?compress=lz4&max_threads=4`) and host failover.
- Connection pool for threads and vibe.d tasks.
