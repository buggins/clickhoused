/++
Formatting D values as ClickHouse SQL literals.

Prefer server-side query parameters (`{name:Type}` placeholders, passed to
`Connection.query`), which never mix data into SQL text. `formatLiteral` is
for the places parameters cannot be used, such as some DDL statements.
`escapeParameter` prepares text for `String`, `Enum` and `JSON` parameters.

Copyright: Copyright © 2026, Vadim Lopatin
License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0).
+/
module clickhoused.literal;

import std.bigint : BigInt, toDecimalString;
import std.datetime.date : Date;
import std.datetime.systime : SysTime;
import std.traits : isArray, isAssociativeArray, isFloatingPoint, isIntegral, isSomeString, Unqual;
import std.typecons : isTuple, Nullable;
import std.uuid : UUID;

import clickhoused.types.decimal : Decimal;
import clickhoused.types.geo : GeoPoint;
import clickhoused.types.ip : IPv4, IPv6;
import clickhoused.types.wideint : Int128, UInt256, isWideInt;

/++
Formats `value` as a SQL literal:
$(UL
    $(LI integers and booleans as is; floating-point numbers with full precision, `inf`, `-inf`, `nan`;)
    $(LI strings and `ubyte[]` in single quotes, with quotes, backslashes and control characters escaped;)
    $(LI `Date` as `toDate32('YYYY-MM-DD')` (years 1900 to 2299);)
    $(LI `SysTime` as `toDateTime64('…', 7, 'UTC')`, the exact point in time;)
    $(LI `UUID` as `toUUID('…')`; D enums as their quoted member name;)
    $(LI `Int128`, `UInt128`, `Int256`, `UInt256` as `toInt128('…')` and so on, and
        `std.bigint.BigInt` as `toInt256('…')`: ClickHouse would read a plain literal
        beyond 64 bits as `Float64`;)
    $(LI `Decimal` as `toDecimal256('…', scale)`, exact; `IPv4`/`IPv6` as `toIPv4('…')`/`toIPv6('…')`;)
    $(LI `std.typecons.Tuple` as `tuple(…)`; associative arrays as `map(key, value, …)`;
        `GeoPoint` as `CAST((x, y) AS Point)`;)
    $(LI `null` and empty `Nullable` as `NULL`; other arrays as `[…]`.)
)
+/
string formatLiteral(T)(auto ref const T value) // attributes inferred: @safe for the types above (unittests)
{
    import std.conv : to;
    import std.format : format;
    import std.math : isInfinity, isNaN;

    alias U = Unqual!T;
    static if (is(U == typeof(null)))
        return "NULL";
    else static if (is(U : Nullable!V, V))
        return value.isNull ? "NULL" : formatLiteral(value.get);
    else static if (is(U == enum))
        return quoteString(value.to!string);
    else static if (is(U == bool))
        return value ? "true" : "false";
    else static if (isIntegral!U)
        return value.to!string;
    else static if (isFloatingPoint!U)
    {
        if (isNaN(value))
            return "nan";
        if (isInfinity(value))
            return value > 0 ? "inf" : "-inf";
        static if (is(U == float))
            return format("%.9g", value);
        else
            return format("%.17g", cast(double) value);
    }
    else static if (isSomeString!U)
        return quoteString(value.to!string);
    else static if (is(U : const(ubyte)[]))
        return quoteString(cast(const(char)[]) value);
    else static if (is(U == Date))
        return "toDate32('" ~ value.toISOExtString() ~ "')";
    else static if (is(U == SysTime))
    {
        import core.time : hnsecs;
        import std.datetime.date : DateTime;
        import std.datetime.timezone : UTC;

        const utc = value.toUTC();
        const dt = cast(DateTime) utc;
        return format("toDateTime64('%04d-%02d-%02d %02d:%02d:%02d.%07d', 7, 'UTC')", dt.year, dt.month, dt.day,
                dt.hour, dt.minute, dt.second, utc.fracSecs.total!"hnsecs");
    }
    else static if (is(U == UUID))
        return "toUUID('" ~ value.toString() ~ "')";
    else static if (isWideInt!U)
        return "to" ~ U.typeName ~ "('" ~ value.toString() ~ "')";
    else static if (is(U == BigInt))
        return "toInt256('" ~ value.toDecimalString() ~ "')";
    else static if (isAssociativeArray!U)
    {
        string s = "map(";
        bool first = true;
        foreach (key, ref item; value)
        {
            s ~= (first ? "" : ", ") ~ formatLiteral(key) ~ ", " ~ formatLiteral(item);
            first = false;
        }
        return s ~ ")";
    }
    else static if (is(U == GeoPoint))
        return "CAST((" ~ formatLiteral(value.x) ~ ", " ~ formatLiteral(value.y) ~ ") AS Point)";
    else static if (isTuple!U)
    {
        string s = "tuple(";
        foreach (i, ref e; value.expand)
            s ~= (i ? ", " : "") ~ formatLiteral(e);
        return s ~ ")";
    }
    else static if (is(U == IPv4) || is(U == IPv6))
        return "to" ~ U.stringof ~ "('" ~ value.toString() ~ "')";
    else static if (is(U == Decimal))
        return "toDecimal256('" ~ value.toFixedString() ~ "', " ~ value.scale.to!string ~ ")";
    else static if (isArray!U)
    {
        string s = "[";
        foreach (i, ref e; value)
            s ~= (i ? ", " : "") ~ formatLiteral(e);
        return s ~ "]";
    }
    else
        static assert(0, "Cannot format values of type " ~ T.stringof ~ " as SQL literals");
}

///
@safe unittest
{
    assert(formatLiteral(42) == "42");
    assert(formatLiteral("it's") == `'it\'s'`);
    assert(formatLiteral([1, 2, 3]) == "[1, 2, 3]");
    assert(formatLiteral(null) == "NULL");
}

@safe unittest
{
    import std.typecons : tuple;

    import std.datetime.date : DateTime;
    import std.datetime.timezone : UTC;
    import core.time : msecs;

    enum Side
    {
        buy,
        sell
    }

    assert(formatLiteral(-5L) == "-5" && formatLiteral(ulong.max) == "18446744073709551615");
    assert(formatLiteral(true) == "true");
    assert(formatLiteral(0.1) == "0.10000000000000001" && formatLiteral(1.5f) == "1.5");
    assert(formatLiteral(double.infinity) == "inf" && formatLiteral(-double.infinity) == "-inf");
    assert(formatLiteral(double.nan) == "nan");
    assert(formatLiteral("a\\b\n\t\0\x01'") == `'a\\b\n\t\0\x01\''`);
    const ubyte[] bytes = [0xFF, 'a'];
    assert(formatLiteral(bytes) == "'\xFFa'");
    assert(formatLiteral(Date(2025, 10, 29)) == "toDate32('2025-10-29')");
    assert(formatLiteral(Int128.min) == "toInt128('-170141183460469231731687303715884105728')");
    assert(formatLiteral(UInt256(5)) == "toUInt256('5')");
    assert(formatLiteral(Decimal.fromString("-1.50")) == "toDecimal256('-1.50', 2)");
    assert(formatLiteral(IPv6.fromString("::1")) == "toIPv6('::1')" && formatLiteral(IPv4(1)) == "toIPv4('0.0.0.1')");
    assert(formatLiteral(tuple(1, "a", [2])) == "tuple(1, 'a', [2])");
    assert(formatLiteral(["k": 1]) == "map('k', 1)" && formatLiteral(cast(int[string]) null) == "map()");
    assert(formatLiteral(GeoPoint(1.5, -2)) == "CAST((1.5, -2) AS Point)");
    assert(formatLiteral([GeoPoint(0, 0)]) == "[CAST((0, 0) AS Point)]");
    assert(formatLiteral(BigInt("-12345678901234567890123")) == "toInt256('-12345678901234567890123')");
    assert(formatLiteral(SysTime(DateTime(2025, 10, 29, 12, 34, 56), UTC()) + 789.msecs)
            == "toDateTime64('2025-10-29 12:34:56.7890000', 7, 'UTC')");
    assert(formatLiteral(
            UUID("00112233-4455-6677-8899-aabbccddeeff"))
            == "toUUID('00112233-4455-6677-8899-aabbccddeeff')");
    assert(formatLiteral(Side.sell) == "'sell'");
    assert(formatLiteral(Nullable!int.init) == "NULL" && formatLiteral(Nullable!int(3)) == "3");
    assert(formatLiteral(["a", "b'"]) == `['a', 'b\'']`);
}

/// Quotes `s` as a SQL string literal.
private string quoteString(scope const(char)[] s) @safe pure
{
    import std.format : format;

    string r = "'";
    foreach (char c; s)
    {
        switch (c)
        {
        case '\'':
            r ~= `\'`;
            break;
        case '\\':
            r ~= `\\`;
            break;
        case '\n':
            r ~= `\n`;
            break;
        case '\r':
            r ~= `\r`;
            break;
        case '\t':
            r ~= `\t`;
            break;
        case '\0':
            r ~= `\0`;
            break;
        default:
            if (c < 0x20 || c == 0x7F)
                r ~= format(`\x%02X`, c);
            else
                r ~= c;
        }
    }
    return r ~ "'";
}

/++
Quotes a column or table name for use in SQL: `name` becomes `` `name` ``.
Backquotes and backslashes inside the name are escaped.
+/
string quoteIdentifier(string name) @safe pure nothrow
{
    string s = "`";
    foreach (char c; name)
    {
        if (c == '`' || c == '\\')
            s ~= '\\';
        s ~= c;
    }
    return s ~ "`";
}

///
@safe pure unittest
{
    assert(quoteIdentifier("price") == "`price`");
    assert(quoteIdentifier("a`b") == "`a\\`b`");
}

/++
Escapes text for a query parameter such as `{name:String}` or `{name:JSON}` (see
`Connection.query`), so that the server gets exactly `value`.

The server reads a parameter of such a type as escaped text: `\t` is a tab,
`\N` is NULL, and a raw newline or tab ends the value, which is an error.
This function turns a backslash, tab, newline, carriage return and NUL into
`\\`, `\t`, `\n`, `\r` and `\0`; all other bytes stay as they are.

Use it for `String`, `FixedString(N)`, `Enum8`, `Enum16` and `JSON` parameters,
also inside `Nullable` and `LowCardinality` (pass `\N` unescaped for NULL).
JSON text needs it too: its own backslashes are otherwise taken by the server
before it parses the JSON. Don't use it on the text of arrays, tuples and maps,
such as `['a','b']`: their strings are quoted and escaped inside that text.
`Variant` parameters aren't covered: the server unescapes their text twice.

Returns: the escaped text; `value` itself if there is nothing to escape.
+/
string escapeParameter(string value) @safe pure nothrow
{
    static char escapeLetter(char c) @safe pure nothrow @nogc
    {
        switch (c)
        {
        case '\\':
            return '\\';
        case '\t':
            return 't';
        case '\n':
            return 'n';
        case '\r':
            return 'r';
        case '\0':
            return '0';
        default:
            return 0; // not escaped
        }
    }

    size_t escapes;
    foreach (char c; value)
        escapes += escapeLetter(c) != 0;
    if (escapes == 0)
        return value;

    string s;
    s.reserve(value.length + escapes);
    foreach (char c; value)
    {
        const letter = escapeLetter(c);
        if (letter)
        {
            s ~= '\\';
            s ~= letter;
        }
        else
            s ~= c;
    }
    return s;
}

///
@safe pure unittest
{
    assert(escapeParameter(`C:\temp`) == `C:\\temp`);
    assert(escapeParameter("two\nlines") == `two\nlines`);
    assert(escapeParameter(`\N`) == `\\N`); // the text \N, not NULL
    assert(escapeParameter("it's fine") == "it's fine"); // quotes need no escaping
}

@safe pure nothrow unittest
{
    assert(escapeParameter(null) is null);
    assert(escapeParameter("\\\t\n\r\0") == `\\\t\n\r\0`);
    assert(escapeParameter("a\tb\0") == `a\tb\0`);
    assert(escapeParameter("\xff\x01é") == "\xff\x01é"); // other bytes are unchanged, valid UTF-8 or not
    const plain = "nothing to escape";
    assert(escapeParameter(plain) is plain);
}
