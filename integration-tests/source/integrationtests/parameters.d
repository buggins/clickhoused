/// Typed query parameters (`QueryParameters`) against a real server.
module integrationtests.parameters;

import core.time : hours, msecs, seconds;
import std.bigint : BigInt;
import std.conv : to;
import std.datetime.date : Date, DateTime;
import std.datetime.systime : SysTime;
import std.datetime.timezone : SimpleTimeZone, UTC;
import std.exception : collectException, enforce;
import std.json : parseJSON;
import std.typecons : Nullable, tuple;
import std.uuid : UUID;
import std.variant : Variant;

import clickhoused;
import integrationtests.server : connectToServer, hasType;

/// A value of every supported type, sent as a parameter and checked by the text the server makes of it.
void testTypedParameters()
{
    auto conn = connectToServer();
    scope (exit)
        conn.close();

    void check(T)(string type, T value, string expected, string expression = "toString({p:$})")
    {
        import std.array : replace;

        const sql = "SELECT ifNull(" ~ expression.replace("$", type) ~ ", 'NULL')";
        string got;
        try
            got = conn.queryValue!string(sql, parameters("p", value));
        catch (ServerException e)
            throw new Exception(type ~ " " ~ expected ~ ": " ~ e.msg, e);
        enforce(got == expected, type ~ ": expected " ~ expected ~ ", got " ~ got);
    }

    check("UInt8", 255, "255");
    check("Int8", -128, "-128");
    check("UInt16", 65_535, "65535");
    check("Int16", short.min, "-32768");
    check("UInt32", uint.max, "4294967295");
    check("Int32", int.min, "-2147483648");
    check("UInt64", ulong.max, "18446744073709551615");
    check("Int64", long.min, "-9223372036854775808");
    check("Int128", Int128(-7), "-7");
    check("UInt128", BigInt(2) ^^ 100, "1267650600228229401496703205376");
    check("Int256", -(BigInt(2) ^^ 200), "-1606938044258990275541962092341162602522202993782792835301376");
    check("UInt256", UInt256(9), "9");
    check("Float32", 1.5f, "1.5");
    check("Float64", 0.1, "0.1");
    check("Float64", -double.infinity, "-inf");
    check("Array(Float64)", [double.nan, -0.0], "[nan,-0]");
    check("Bool", true, "true");
    check("Decimal(9, 2)", Decimal.fromString("-1.25"), "-1.25");
    check("Decimal(76, 6)", "12345678901234567890.000001", "12345678901234567890.000001");
    check("UUID", UUID("61f0c404-5cb3-11e7-907b-a6006ad3dba0"), "61f0c404-5cb3-11e7-907b-a6006ad3dba0");
    check("IPv4", IPv4(0x01020304), "1.2.3.4");
    check("IPv6", IPv6.fromString("2001:db8::1"), "2001:db8::1");

    string all;
    foreach (i; 0 .. 256)
        all ~= cast(char) i;
    foreach (s; ["", `\N`, `C:\temp`, "it's\ta\nb", all])
    {
        check("String", s, s);
        check("LowCardinality(String)", s, s);
        check("Nullable(String)", s, s);
        check("Array(String)", ["x", s], s, "{p:$}[2]");
        check("Map(String, String)", [s: s], s ~ s, "concat(mapKeys({p:$})[1], mapValues({p:$})[1])");
        check("Tuple(UInt8, String)", tuple(1, s), s, "tupleElement({p:$}, 2)");
    }
    check("FixedString(3)", "a\\\n", "a\\\n");
    check(`Enum8('a\\tb' = 1)`, `a\tb`, `a\tb`);
    check("Array(Enum16('x' = 1000))", ["x"], "['x']");

    check("Nullable(UInt8)", null, "NULL");
    check("Nullable(String)", null, "NULL");
    check("Array(Nullable(String))", [Nullable!string("NULL"), Nullable!string()], "['NULL',NULL]");
    check("Array(Array(UInt8))", [[1, 2], [], [3]], "[[1,2],[],[3]]");
    check("Map(String, Array(Date))", ["d": [Date(2026, 12, 30)]], "{'d':['2026-12-30']}");
    check("Point", GeoPoint(1.5, -2), "(1.5,-2)");
    check("Polygon", [[GeoPoint(0, 0), GeoPoint(0, 1)]], "[[(0,0),(0,1)]]");
    check("Int64", Variant(5), "5");

    // points in time, whatever the timezones
    const t = SysTime(DateTime(2026, 12, 30, 3, 0, 5), 250.msecs, new immutable SimpleTimeZone(3.hours));
    const early = SysTime(DateTime(1970, 1, 1, 0, 0, 5), 250.msecs, UTC());
    const old = SysTime(DateTime(1969, 12, 31, 23, 59, 59), 500.msecs, UTC());
    check("DateTime('UTC')", t, "2026-12-30 00:00:05");
    check("DateTime('Asia/Tokyo')", t, "2026-12-30 09:00:05");
    check("DateTime", t, "1798588805", "toString(toUnixTimestamp({p:$}))");
    check("DateTime", early, "5", "toString(toUnixTimestamp({p:$}))");
    check("DateTime64(3)", t, "1798588805250", "toString(toUnixTimestamp64Milli({p:$}))");
    check("DateTime64(3)", early, "5250", "toString(toUnixTimestamp64Milli({p:$}))");
    check("DateTime64(3, 'UTC')", old, "1969-12-31 23:59:59.500");
    check("Array(DateTime64(3, 'UTC'))", [t, early, old],
            "['2026-12-30 00:00:05.250','1970-01-01 00:00:05.250','1969-12-31 23:59:59.500']");
    check("Map(String, DateTime('UTC'))", ["t": t], "{'t':'2026-12-30 00:00:05'}");
    // local times
    check("Date", Date(2026, 12, 30), "2026-12-30");
    check("Date32", Date(1900, 1, 1), "1900-01-01");
    check("DateTime", Date(2026, 12, 30), "2026-12-30 00:00:00");
    check("DateTime64(1, 'Asia/Tokyo')", "2026-12-30 01:02:03.4", "2026-12-30 01:02:03.4");
    // the first and last time that DateTime64 holds, and the wider range from 26.7 on
    check("DateTime64(0, 'Asia/Tokyo')", Date(1900, 1, 1), "1900-01-01 00:00:00");
    check("DateTime64(0, 'UTC')", SysTime(DateTime(2299, 12, 31, 23, 59, 59), UTC()), "2299-12-31 23:59:59");
    const far = SysTime(DateTime(9999, 12, 31), UTC());
    const v = conn.serverInfo;
    if (v.versionMajor > 26 || (v.versionMajor == 26 && v.versionMinor >= 7))
    {
        check("DateTime64(0, 'UTC')", far, "9999-12-31 00:00:00");
        check("DateTime64(0, 'UTC')", SysTime(DateTime(1, 1, 1), UTC()), "0001-01-01 00:00:00");
    }
    else
        enforce(collectException!ClientException(conn.query("SELECT {p:DateTime64(0)}", parameters("p", far))) !is null,
                "a time the server can't hold");

    if (conn.hasType("Time"))
    {
        conn.exec("SET enable_time_time64_type = 1"); // off by default before 25.12
        check("Time", -5.seconds, "-00:00:05");
        check("Array(Time64(3))", [90_250.msecs], "['00:01:30.250']");
    }
    if (conn.hasType("BFloat16"))
        check("BFloat16", 1.5, "1.5");
    if (conn.hasType("JSON") && (v.versionMajor > 24))
    {
        conn.exec("SET enable_json_type = 1");
        check("JSON", parseJSON(`{"a":"x\\y\n"}`), "x\\y\n", "toString(getSubcolumn({p:$}, 'a'))");
    }

    // every way to run a query, with settings
    static struct Row
    {
        ulong n;
        string s;
    }

    const sql = "SELECT number AS n, {s:String} AS s FROM numbers({n:UInt64}) SETTINGS max_block_size = 1";
    QueryParameters p;
    p["n"] = 3;
    p["s"] = `a\b`;
    ulong[] seen;
    foreach (row; conn.query!Row(sql, p))
    {
        enforce(row.s == `a\b`, "query!T with parameters");
        seen ~= row.n;
    }
    enforce(seen == [0, 1, 2], "query!T with parameters: rows");
    enforce(conn.queryRow!Row(sql, p) == Row(0, `a\b`), "queryRow with parameters");
    enforce(conn.queryValue!ulong("SELECT {n:UInt8} + toUInt64(getSetting('max_threads'))", parameters("n", 1),
            ["max_threads": "5"]) == 6, "parameters with settings");
    auto result = conn.query("SELECT queryID()", QueryParameters(), null, "clickhoused-typed-parameters");
    enforce(result.front.columns[0].getString(0) == "clickhoused-typed-parameters", "query ID");
    result.close();

    conn.exec("CREATE TEMPORARY TABLE params_t (a UInt32, s String, t Nullable(DateTime64(3)))");
    conn.exec("INSERT INTO {table:Identifier} VALUES ({a:UInt32}, {s:String}, {t:Nullable(DateTime64(3))})",
            parameters("table", "params_t", "a", 7, "s", "it's", "t", t));
    enforce(conn.queryValue!string(
            "SELECT concat(toString(a), s, toString(toUnixTimestamp64Milli(t))) FROM params_t "
            ~ "WHERE a IN {ids:Array(UInt32)} AND s = {s:String} LIMIT {max:UInt8}", parameters("ids", [
            1, 7
    ], "s", "it's", "max", 1)) == "7it's1798588805250", "INSERT and WHERE with parameters");
}

/// Wrong parameters are refused before anything is sent: the connection stays usable.
void testTypedParameterErrors()
{
    import std.algorithm.searching : canFind;

    auto conn = connectToServer();
    scope (exit)
        conn.close();

    void refused(string sql, QueryParameters p, string message)
    {
        const e = collectException!ClientException(conn.exec(sql, p));
        enforce(e !is null && e.msg.canFind(message), sql ~ ": " ~ (e is null ? "accepted" : e.msg));
        enforce(conn.isOpen && conn.queryValue!int("SELECT 1") == 1, "connection usable after: " ~ sql);
    }

    refused("SELECT {p:UInt8}", parameters("p", 300), "{p:UInt8}");
    refused("SELECT {p:String}", parameters("p", null), "{p:String}");
    refused("SELECT {p:UInt8}, {q:UInt8}", parameters("p", 1), "{q:UInt8}");
    refused("SELECT {p:UInt8}", parameters("p", 1, "q", 1), "'q'");
    refused("SELECT {p:TEXT}", parameters("p", "x"), "not TEXT");

    // while a result is open the connection is busy, parameters or not
    auto result = conn.query("SELECT number FROM numbers({n:UInt8})", parameters("n", 5));
    enforce(collectException!ClientException(conn.query("SELECT {p:UInt8}", parameters("p", 1))) !is null, "busy");
    result.close();
}
