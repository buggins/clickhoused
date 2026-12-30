# clickhoused

[![CI](https://github.com/buggins/clickhoused/actions/workflows/ci.yml/badge.svg)](https://github.com/buggins/clickhoused/actions/workflows/ci.yml)
[![DUB](https://img.shields.io/dub/v/clickhoused)](https://code.dlang.org/packages/clickhoused)
[![Docs](https://img.shields.io/badge/docs-dpldocs-blue.svg)](https://clickhoused.dpldocs.info/)
[![License: BSL-1.0](https://img.shields.io/badge/license-BSL--1.0-blue.svg)](LICENSE)

A native [ClickHouse](https://clickhouse.com) client library for the [D programming language](https://dlang.org).

- **Pure D.** It implements the ClickHouse native TCP protocol (port 9000) directly. LZ4 compression is built in; nothing else is needed. Its only dependency, [dbwire](https://github.com/buggins/dbwire), is pure D too: the I/O, TLS and pool code shared with other native database connectors.
- **TLS** (port 9440, e.g. ClickHouse Cloud) through the system's OpenSSL, loaded only when a secure connection is made.
- **Threads and fibers.** It works in ordinary threads (Phobos sockets) and in [vibe.d](https://vibed.org) tasks (vibe-core sockets), and chooses automatically. vibe-core is used only if your project depends on it.
- **Structs or columns.** Map query results to D structs, or process whole columns as D arrays.
- **Streaming** in both directions, a **connection pool**, **failover** between servers, and **cancellation**.

Supports ClickHouse 23.8 and newer, and D compilers with frontend 2.097 or newer (DMD 2.097+, LDC 1.27+, GDC 12+).

> **Status: stable (1.0).** No release within 1.x breaks the stable API: see [API stability](#api-stability). See also the [limitations](#limitations).

## Installation

clickhoused is on [code.dlang.org](https://code.dlang.org/packages/clickhoused). Add it to your `dub.json`:

```json
"dependencies": {
    "clickhoused": "~>1.0"
}
```

## Quick start

```d
import clickhoused;
import std.datetime;
import std.stdio;

struct Trade
{
    @column("ts") SysTime time;   // maps to column `ts`
    string symbol;
    double price;
    uint quantity;
}

void main()
{
    auto conn = new Connection("clickhouse://default:@localhost:9000/default");
    scope (exit) conn.close();

    conn.exec(`CREATE TABLE IF NOT EXISTS trades (ts DateTime64(3), symbol LowCardinality(String),
               price Float64, quantity UInt32) ENGINE = MergeTree ORDER BY ts`);

    Trade[] trades = [Trade(Clock.currTime, "AAPL", 230.5, 100)];
    conn.insert("trades", trades);                      // any range of structs

    // Rows as structs; {sym:String} is a server-side query parameter
    foreach (t; conn.query!Trade("SELECT * FROM trades WHERE symbol = {sym:String}", null, ["sym": "AAPL"]))
        writeln(t.time, " ", t.price);

    // A single value
    const count = conn.queryValue!ulong("SELECT count() FROM trades");

    // Whole columns as D arrays, block by block
    foreach (block; conn.query("SELECT price FROM trades"))
        writeln(block.column!Float64Column("price").data);
}
```

Runnable examples: [`examples/basic`](examples/basic/source/app.d) (`dub run :example-basic`) and [`examples/vibe`](examples/vibe/source/app.d) (`dub run :example-vibe`).

## Usage

### Connecting

```d
auto conn = new Connection("clickhouse://user:password@host1:9000,host2:9000/db?compress=lz4&max_threads=4");
```

- **Several hosts** are tried in order, and the first that answers is used. Add `host_selection=random` to spread connections over them.
- **Options:** `compress` (`none`, `lz4`, `zstd`), `connect_timeout`, `send_timeout`, `receive_timeout` (seconds), `io_mode` or `io` (`auto`, `phobos`, `vibe`), `client_name`, `quota_key`, and the [TLS](#tls) options (`secure`, ...).
- **Special characters** in the user name, password or database, such as `/`, `?` and `@`, must be percent-encoded (`@` is `%40`).
- **Ports** default to 9000, or 9440 with `secure=true`.
- **Settings:** any other parameter is sent to the server as a setting.

All options are also available as fields of `ConnectionOptions`, for building them in code.

### Queries

- `conn.query(sql)` returns the result as a lazy range of blocks.
  - Each block's columns are typed arrays (`UInt64Column.data` is a `ulong[]`).
  - Every column also has per-cell getters with conversions: `getLong`, `getString`, `getSysTime`, `isNull`, `getVariant`, and others.
- `conn.query!T(sql)`, `conn.queryRow!T(sql)` and `conn.queryValue!T(sql)` map the result to structs or values.
- `conn.query(sql).rows` reads row by row without a struct. `get!T` converts a value to any type a struct field may have:

    ```d
    foreach (row; conn.query("SELECT id, name, ts FROM events").rows)
        writeln(row["id"].get!long, " ", row["name"], " ", row[2].get!SysTime);
    ```
  - `row.cells` goes over all columns; each cell also has `isNull`, `name`, `typeName` and `toString`.
  - The connection stays busy until all rows are read. If the loop may end early, with `break` or an exception, close the rows:

    ```d
    auto rows = conn.query(sql).rows;
    scope (exit) rows.close();
    foreach (row; rows) { /* ... */ }
    ```
- `conn.exec(sql)` runs a statement and returns its statistics.
- **Parameters:** placeholders like `{name:Type}` are filled on the server, so values are never mixed into the SQL text. Pass D values with `parameters(name, value, ...)`:

    ```d
    conn.query("SELECT * FROM files WHERE path = {path:String} AND time >= {since:DateTime}",
        parameters("path", path, "since", since));
    ```
  - The placeholder's type decides how a value is converted, by the same rules as in an insert: strings need no escaping, a `SysTime` keeps its point in time, `null` is NULL, and arrays, maps and structs work too.
  - A value that doesn't fit, a placeholder without a value or a value without a placeholder is a `ClientException`. Nothing is sent, and the connection stays usable.
  - `query!T`, `queryRow!T`, `queryValue!T` and `exec` take parameters the same way, before the settings. To collect them one by one, use `QueryParameters p; p["path"] = path;`.
  - `Variant`, `Dynamic` and `Geometry` placeholders are not supported. The [API docs](https://clickhoused.dpldocs.info/clickhoused.parameters.html) list the other limits.
  - Don't give a parameter the name of a server setting, such as `limit` or `offset`: servers before 26.7 refuse it, also for parameters as text.
- **Parameters as text:** `query` also takes a `string[string]` after the settings, with text that the server parses as the placeholder's type: `42`, `2026-12-30`, `['a','b']`, and `\N` for NULL.
  - Pass text for a `String`, `Enum` or `JSON` through `escapeParameter(text)`. The server reads it as escaped text, so a backslash, tab or newline would otherwise change the value or fail.

    ```d
    conn.query("SELECT * FROM files WHERE path = {path:String}", null, ["path": escapeParameter(path)]);
    ```
- **Literals:** where parameters cannot be used, `formatLiteral(value)` produces a safe SQL literal.
- **Ending early:** a result keeps the connection busy until it is read to the end or closed. `result.close()` cancels the query, and `conn.cancel()` works from another thread or task.

### Inserting

```d
auto ins = conn.beginInsert("INSERT INTO trades (ts, symbol, price, quantity) VALUES");
scope (failure) ins.abort();
foreach (row; source)
    ins.addRow(row.time, row.symbol, row.price, row.quantity);   // sent in blocks automatically
ins.finish();
```

`ins.addStruct(s)` adds a struct instead. `conn.insert(table, block)` inserts a ready-made block, and `conn.insert(table, structs)` a range of structs. Values are converted to the column types with range checks.

To transform rows on the server while inserting them, use the `input()` table function; the query must end with `FORMAT Native`, and the rows sent have the structure given to `input()`:

```d
auto ins = conn.beginInsert("INSERT INTO events SELECT id, parseDateTimeBestEffort(time), lower(name) "
    ~ "FROM input('id UInt64, time String, name String') FORMAT Native");
ins.addRow(1, "2026-11-02T10:00:00Z", "Login");
ins.finish();
```

### Connection pool

```d
auto pool = new ConnectionPool("clickhouse://localhost/default?pool_max=8");
{
    auto conn = pool.lockConnection();   // returned to the pool at the end of the scope
    conn.exec("...");
}
```

- **Threads:** all threads share the connections.
- **vibe.d:** each thread has its own set, because a vibe.d connection cannot move between event loops.
- **Options:** `pool_max`, `pool_wait_timeout`, `pool_max_idle_time`, `pool_max_lifetime`, `pool_ping_after_idle`.

### vibe.d

Nothing special is needed. Inside a vibe.d task, connections automatically use vibe-core sockets, so waiting for ClickHouse suspends only that task.

### Compression

`compress=lz4` (or `ConnectionOptions.compression = Compression.lz4`) is pure D and always available. It usually pays off for remote servers.

`compress=zstd` uses the system zstd library and needs the `zstd` configuration:

```json
"subConfigurations": { "clickhoused": "zstd" }
```

### TLS

Add `secure=true` (or set `ConnectionOptions.secure`). The port then defaults to 9440:

```d
auto conn = new Connection("clickhouse://user:password@abc123.eu-west-1.aws.clickhouse.cloud/default?secure=true");
writeln(conn.tlsVersion); // e.g. "TLSv1.3"
```

- **Verification:** the server certificate and host name are checked against the system's trusted certificates (on Windows, the Windows certificate store); TLS 1.2 or newer is required. For a private CA, add `tls_ca_file=/path/to/ca.pem`. `skip_verify=true` turns verification off; use it only for development.
- **Client certificates:** `tls_cert_file` and `tls_key_file` (PEM files). ClickHouse can log in a user by certificate alone (`ssl_certificates` in the user's settings).
- **Server name:** `tls_server_name=db.example.com` sets the name that is sent and verified, when you connect through an IP address or a tunnel.
- In code, the same settings are in `ConnectionOptions.tls` (`TlsOptions`).

TLS uses the system's OpenSSL library (1.1.1 or 3.x). It is loaded when the first secure connection is made, so builds that never use TLS don't need it, and nothing changes in `dub.json`:

- **Linux:** usually installed already (`libssl3` or `openssl` package).
- **macOS:** `brew install openssl@3`.
- **Windows:** `libssl-3-x64.dll` and `libcrypto-3-x64.dll` next to the program or in `PATH`, e.g. from an OpenSSL installer for Windows.

Call `loadOpenSsl()` at startup to fail early, or `loadOpenSsl(sslPath, cryptoPath)` to load specific files.

## Supported types

| ClickHouse | D column class | D value |
|---|---|---|
| `UInt8`…`UInt64`, `Int8`…`Int64` | `UInt8Column`…`Int64Column` | `ubyte`…`long` |
| `Int128`, `UInt128`, `Int256`, `UInt256` | `Int128Column`…`UInt256Column` | `Int128`…`UInt256` (exact; convert to `BigInt` for arithmetic), or `std.bigint.BigInt` |
| `Float32`, `Float64` | `Float32Column`, `Float64Column` | `float`, `double` |
| `BFloat16` | `BFloat16Column` (raw 16-bit values) | `float` (written values are truncated to 16 bits, as the server does) |
| `Decimal(P, S)`, `Decimal32(S)`…`Decimal256(S)` | `Decimal32Column`…`Decimal256Column` | `Decimal` (exact), `string`, `double` |
| `Bool` | `BoolColumn` | `bool` |
| `String`, `FixedString(N)` | `StringColumn`, `FixedStringColumn` | `string`, `ubyte[]` |
| `Date`, `Date32` | `DateColumn`, `Date32Column` | `Date` |
| `DateTime[(tz)]`, `DateTime64(p[, tz])` | `DateTimeColumn`, `DateTime64Column` | `SysTime` |
| `Time`, `Time64(p)` (25.6+) | `TimeColumn`, `Time64Column` | `Duration` (±999:59:59), or `TimeOfDay` from 00:00:00 to 23:59:59 |
| `UUID` | `UUIDColumn` | `UUID` |
| `IPv4`, `IPv6` | `IPv4Column`, `IPv6Column` | `IPv4`, `IPv6` (also `string`; `uint` for IPv4) |
| `Enum8`, `Enum16` | `Enum8Column`, `Enum16Column` | label `string`, or a D `enum` |
| `Nullable(T)` | `NullableColumn` | `Nullable!T` |
| `Array(T)`, nested too | `ArrayColumn` | `T[]` (e.g. `long[]`, `string[][]`, `Nullable!int[]`) |
| `Tuple(T1, ...)`, named too | `TupleColumn` | a struct or `std.typecons.Tuple` (by element name if named, else by position) |
| `Map(K, V)` | `MapColumn` | `V[K]`, or `Tuple!(K, V)[]` to keep order and repeated keys |
| `Point`, `Ring`, `LineString`, `MultiLineString`, `Polygon`, `MultiPolygon`, `MultiPoint` | `TupleColumn`, `ArrayColumn` | `GeoPoint`, `GeoPoint[]`, `GeoPoint[][]`, `GeoPoint[][][]` |
| `Variant(T1, ...)`, `Geometry` | `VariantColumn` (`discriminators` plus a column per alternative) | `std.variant.Variant` (NULL as an empty one), or the D type of the held value |
| `Dynamic` | `DynamicColumn` (the values as a `VariantColumn` of the types seen) | as for Variant; on insert the type comes from the D value (`long` is `Int64`, `long[]` `Array(Int64)`, a struct a named `Tuple`), or `appendTyped` |
| `JSON[(...)]` | `JsonColumn` (JSON text per row) | `string` (JSON text) or `std.json.JSONValue` |
| `Nested(a T, b U)` | with `flatten_nested = 1` (the default): separate `Array` columns `n.a`, `n.b`; with `flatten_nested = 0`: `ArrayColumn` of a named `TupleColumn` | `T[]` per column (`@column("n.a")`), or an array of structs with fields `a`, `b` |
| `LowCardinality(T)`, also in arrays | `LowCardinalityColumn`; `block.column!StringColumn(...)` etc. return its decoded values | as for `T` |

## API stability

clickhoused follows [semantic versioning](https://semver.org): no release within 1.x breaks the stable API, and a symbol to be removed is first marked `deprecated` for at least one minor release.

- **Stable:**
  - everything `import clickhoused;` gives, except the internal names below;
  - `clickhoused.io.backend` (`IoBackend`, `PoolSync`, `backendFor`, ...), for code that builds on clickhoused, such as ddbc;
  - the names of the connection string parameters;
  - documented behaviour, such as the text that `getString` returns, range checks and the handling of NULL.
- **Internal**, may change in any release:
  - `clickhoused.protocol.*`, `clickhoused.compress.*` and the other `clickhoused.io.*` modules, apart from the names in them that `import clickhoused;` gives (`Compression`, `Transport`, `TlsOptions`, ...);
  - `clickhoused.types.parser`, `textlist` and `floattext`;
  - `readBlock`, `writeBlock` and `writeEmptyBlock`, and the columns' `readData`, `writeData`, `readStatePrefix` and `writeStatePrefix`. Own subclasses of `Column` are not supported.
- **Compilers:** D frontend 2.097 or newer for all of 1.x.
- **Servers:** ClickHouse 23.8 or newer.

Types that come from [dbwire](https://github.com/buggins/dbwire), such as `Decimal` and `Int128`, are covered by its own promise, which is the same.

## Limitations

- **Column types not supported yet:** `SimpleAggregateFunction` and `AggregateFunction`, the `Interval` types, `QBit`, and the 512-bit `Int512`, `UInt512` and `Decimal512`. Selecting one fails with an error that names the type, and closes the connection. Convert such a column in the query instead: `CAST(total AS UInt64)`, `finalizeAggregation(state)` for an aggregate state, or `toString(...)`.
- TLS needs the system's OpenSSL; on macOS that is Homebrew's (the built-in LibreSSL is not used).
- `Dynamic` values that overflow a column's `max_types` can only be read from servers 25.6 and newer, which send them in a client-friendly form (requested automatically; see `ConnectionOptions.simpleNativeFormats`). Older servers send them binary-encoded, and reading such a value throws.
- `JSON` columns are read and written as JSON text, which needs ClickHouse 24.10 or newer (the setting is requested automatically; see `ConnectionOptions.simpleNativeFormats`). Older servers send JSON in an internal form, and reading it fails with a clear error. The old experimental `Object('json')` type is not supported.
- On Windows, timezone names fall back to UTC (no system timezone database). The point in time stays correct.

## Building and testing

```sh
dub build                                     # library
dub test                                      # unit tests, no server needed
CLICKHOUSE_HOST=localhost:9000 dub run :integration-tests-phobos   # integration tests, threads
CLICKHOUSE_HOST=localhost:9000 dub run :integration-tests-vibe     # integration tests, vibe.d fibers
```

To run the integration tests over TLS, start a test server with `sh integration-tests/tls/start-server.sh`; the script's header shows the environment variables to set.

API documentation: [clickhoused.dpldocs.info](https://clickhoused.dpldocs.info/). See [CONTRIBUTING.md](CONTRIBUTING.md). Changes are listed in [CHANGELOG.md](CHANGELOG.md), and third-party code in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

[Boost Software License 1.0](LICENSE).

This is an unofficial project. It is not affiliated with or endorsed by ClickHouse, Inc. ClickHouse is a trademark of ClickHouse, Inc.
