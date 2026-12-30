/++
Typed values for the `{name:Type}` placeholders of a query.

`QueryParameters` holds D values under the names of the placeholders. When the
query is sent, each value is converted to the type its placeholder names, by
the same rules as a value inserted into a column of that type: a `long` that
doesn't fit a `UInt8` is an error, where the server would silently store
another number, and a `SysTime` keeps its point in time in every timezone.

Copyright: Copyright © 2026, Vadim Lopatin
License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0).
+/
module clickhoused.parameters;

import std.conv : to;
import std.traits : isSomeString;

import clickhoused.exception : ClickHouseException, ClientException;
import clickhoused.literal : escapeParameter;
import clickhoused.mapping : appendValue;
import clickhoused.types.array : ArrayColumn;
import clickhoused.types.column : Column;
import clickhoused.types.datetime : DateTime64Column, DateTimeColumn, resolveTimeZone;
import clickhoused.types.dynamic : DynamicColumn;
import clickhoused.types.factory : createColumn;
import clickhoused.types.lowcardinality : LowCardinalityColumn;
import clickhoused.types.map : MapColumn;
import clickhoused.types.misc : NullableColumn;
import clickhoused.types.tuple : TupleColumn;
import clickhoused.types.variant : VariantColumn;

/++
Values for the `{name:Type}` placeholders of a query, by name. Make them with
`parameters`, or one by one: `p["name"] = value`.

A value may have any D type that an insert accepts for the placeholder's type
(see `clickhoused.mapping.appendValue`): numbers, `bool`, strings, `ubyte[]`,
`Date`, `SysTime`, `Duration`, `UUID`, `Decimal`, arrays, associative arrays,
structs for a `Tuple`, and `null` or an empty `Nullable` for NULL.

A value is converted when the query is sent, so don't change an array before that.

$(UL
    $(LI `Variant`, `Dynamic` and `Geometry` placeholders are not supported: the server
        would guess the type of the value from its text.)
    $(LI `Identifier` placeholders take a string. Any other type must have the name that ClickHouse
        gives it: `String`, not the alias `TEXT`.)
    $(LI Servers before 26.7 refuse a parameter with the name of a setting, such as `limit`, `offset` or
        `max_threads`; some then close the connection. Choose another name.)
    $(LI `DateTime` and `DateTime64` get the exact point in time of a `SysTime`. Before 1970 a
        `DateTime64` is sent as local time: its placeholder must name a timezone, best
        `DateTime64(3, 'UTC')`, since in others an hour that a clock change repeats is ambiguous.
        A `Date` or a string is local time in the timezone of the placeholder's type; the server decides
        what a time means that a clock change skips or repeats.)
    $(LI `DateTime64` holds the years 1900 to 2299, on servers from 26.7 on 1 to 9999; other values are refused.)
    $(LI Older servers (such as 23.8 and 25.8) read the text of floating-point numbers less exactly: a very
        large or small one can differ in its last digit. Newer ones, such as 26.12, read it exactly.)
)
+/
struct QueryParameters
{
    private static struct Entry
    {
        string name;
        void delegate(Column column) @safe append; // appends the value to a column of the placeholder's type
        bool isText; // the value is a string, also in `text`
        string text;
    }

    private Entry[] entries;

    /// Sets the value of the placeholders called `name`, replacing an earlier one.
    void opIndexAssign(T)(T value, string name)
    {
        Entry entry;
        entry.name = name;
        entry.append = &(new Holder!T(value)).append;
        static if (isSomeString!T)
        {
            entry.isText = true;
            entry.text = value.to!string;
        }
        foreach (i, ref e; entries)
            if (e.name == name)
            {
                entries = entries[0 .. i] ~ entry ~ entries[i + 1 .. $]; // a new array: copies of this struct share the old one
                return;
            }
        entries ~= entry;
    }

    /// Whether there is a value called `name`.
    bool opBinaryRight(string op : "in")(string name) const @safe pure nothrow @nogc
    {
        foreach (ref e; entries)
            if (e.name == name)
                return true;
        return false;
    }

    /// Number of values.
    size_t length() const @safe pure nothrow @nogc
    {
        return entries.length;
    }

    /++
    The values as the text the server expects for the placeholders in `sql`.

    Params:
        sql = the query.
        timezone = the server's timezone, for date and time types that don't name one.
        wideDateTime64 = whether the server's `DateTime64` holds the years 1 to 9999 (from 26.7 on),
            not only 1900 to 2299.

    Throws: `ClientException` if a value doesn't fit its placeholder, a placeholder
        has no value, or a value no placeholder.
    +/
    package(clickhoused) string[string] toText(string sql, string timezone, bool wideDateTime64 = false) const @safe
    {
        string[string] texts;
        string[string] types; // the type each text was made for, for the error message
        foreach (p; findPlaceholders(sql))
        {
            const(Entry)* entry;
            foreach (i; 0 .. entries.length)
                if (entries[i].name == p.name)
                    entry = &entries[i];
            if (entry is null)
                throw new ClientException("No value for the query parameter {" ~ p.name ~ ":" ~ p.type ~ "}");
            const text = convert(*entry, p, timezone, wideDateTime64);
            if (auto previous = p.name in texts)
                if (*previous != text)
                    throw new ClientException("The query parameter '" ~ p.name ~ "' can't have both the types "
                            ~ types[p.name] ~ " and " ~ p.type ~ ": its value is sent once, and would differ");
            texts[p.name] = text;
            types[p.name] = p.type;
        }
        foreach (ref e; entries)
            if (e.name !in texts)
                throw new ClientException(
                        "The query has no placeholder {" ~ e.name
                        ~ ":Type} for the query parameter '" ~ e.name ~ "'");
        return texts;
    }

    private static string convert(ref const Entry entry, Placeholder p, string timezone, bool wideDateTime64) @safe
    {
        const what = "Query parameter {" ~ p.name ~ ":" ~ p.type ~ "}: ";
        if (p.type == "Identifier") // not a column type; the server takes the text as it is
        {
            if (!entry.isText)
                throw new ClientException(what ~ "an Identifier takes only a string");
            return entry.text;
        }
        Column column;
        try
            column = createColumn(p.name, p.type, timezone);
        catch (ClickHouseException e)
            throw new ClientException(what ~ e.msg ~ ". Write the type as ClickHouse names it (String, not TEXT), "
                    ~ "or pass the parameters as text (string[string])");
        prepare(column, what);
        try
            entry.append(column);
        catch (ClickHouseException e)
            throw new ClientException(what ~ e.msg);
        return TextWriter(what, wideDateTime64).text(column, 0, false);
    }
}

// Keeps a value until it is appended. (A closure can't hold a type with a destructor, such as std.variant.Variant.)
private final class Holder(T)
{
    private T value;

    this(ref T value)
    {
        this.value = value;
    }

    void append(Column column) @safe
    {
        appendValue(column, value);
    }
}

///
@safe unittest
{
    QueryParameters p;
    p["id"] = 42;
    p["names"] = ["a", "b"];
    assert("id" in p && p.length == 2);
}

/++
Query parameters from names and values in turn: `parameters("id", 42, "name", "x")`.

Throws: `ClientException` if a name is given twice.
+/
QueryParameters parameters(Args...)(Args args)
{
    static assert(args.length % 2 == 0, "parameters expects a value after each name");
    QueryParameters p;
    static foreach (i; 0 .. args.length / 2)
    {
        static assert(is(Args[2 * i] : string), "parameters expects a name before each value, not a "
                ~ Args[2 * i].stringof);
        if (args[2 * i] in p)
            throw new ClientException("The query parameter '" ~ args[2 * i] ~ "' is given twice");
        p[args[2 * i]] = args[2 * i + 1];
    }
    return p;
}

///
@safe unittest
{
    import std.datetime.date : Date;

    const p = parameters("path", `C:\temp`, "since", Date(2026, 12, 30));
    assert(p.length == 2);
}

// Prepares a column, with those inside it, for the value of a parameter
private void prepare(Column column, string what) @safe
{
    if (cast(VariantColumn) column || cast(DynamicColumn) column)
        throw new ClientException(what ~ "typed values are not supported for " ~ column.typeName
                ~ ", because the server guesses the type from the text");
    if (auto c = cast(NullableColumn) column)
        prepare(c.nested, what);
    else if (auto c = cast(LowCardinalityColumn) column)
        prepare(c.values, what);
    else if (auto c = cast(ArrayColumn) column)
        prepare(c.elements, what);
    else if (auto c = cast(MapColumn) column)
        prepare(c.entries, what);
    else if (auto c = cast(TupleColumn) column)
    {
        foreach (e; c.elements)
            prepare(e, what);
    }
    else if (auto c = cast(DateTimeColumn) column)
        c.localTimes.enabled = true;
    else if (auto c = cast(DateTime64Column) column)
        c.localTimes.enabled = true;
}

// Writes a value of a column as the server reads it in a parameter
private struct TextWriter
{
    string what; // start of the error messages
    bool wideDateTime64;

    // The value in `row`; `nested` in an array, tuple or map
    string text(const Column column, size_t row, bool nested) const @safe
    {
        if (auto c = cast(const NullableColumn) column)
        {
            if (c.isNull(row))
                return nested ? "NULL" : `\N`;
            return text(c.nested, row, nested);
        }
        if (auto c = cast(const LowCardinalityColumn) column)
            return text(c.values, row, nested);
        if (auto c = cast(const ArrayColumn) column)
            return list('[', ']', c.rowStart(row), c.rowEnd(row), (size_t i) => text(c.elements, i, true));
        if (auto c = cast(const MapColumn) column)
            return list('{', '}', c.entries.rowStart(row), c.entries.rowEnd(row),
                    (size_t i) => text(c.keys, i, true) ~ ":" ~ text(c.values, i, true));
        if (auto c = cast(const TupleColumn) column)
            return list('(', ')', 0, c.elements.length, (size_t i) => text(c.elements[i], row, true));

        string time;
        if (auto c = cast(const DateTimeColumn) column)
            time = row in c.localTimes.times ? c.localText(row) : unixTimeText(c.data[row], 0);
        else if (auto c = cast(const DateTime64Column) column)
            time = dateTime64Text(c, row);
        if (time.length)
            return nested ? "'" ~ time ~ "'" : time;
        return nested ? column.getQuotedString(row) : escapeParameter(column.getString(row));
    }

    private static string list(char open, char close, size_t start, size_t end,
            scope string delegate(size_t i) @safe item) @safe
    {
        import std.array : appender;

        auto s = appender!string;
        s.put(open);
        foreach (i; start .. end)
        {
            if (i > start)
                s.put(',');
            s.put(item(i));
        }
        s.put(close);
        return s.data;
    }

    private string dateTime64Text(const DateTime64Column c, size_t row) const @safe
    {
        import std.algorithm.searching : canFind;

        const firstYear = wideDateTime64 ? 1 : 1900;
        const lastYear = wideDateTime64 ? 9999 : 2299;
        // the server would silently store the nearest time it can hold
        void checkRange(bool fits, lazy string time) @safe
        {
            if (!fits)
                throw new ClientException(what ~ "the time " ~ time ~ " is outside the years " ~ firstYear.to!string
                        ~ " to " ~ lastYear.to!string ~ " that the server's DateTime64 holds");
        }

        if (auto local = row in c.localTimes.times)
        {
            checkRange(local.year >= firstYear && local.year <= lastYear, c.localText(row));
            return c.localText(row);
        }
        if (c.data[row] >= 0)
        {
            const last = wideDateTime64 ? 253_402_300_799 : 10_413_791_999; // the end of the last year in UTC
            checkRange(c.data[row] / 10L ^^ c.precision <= last, c.getString(row));
            return unixTimeText(c.data[row], c.precision);
        }
        // Before 1970 as local time: ClickHouse 23.8 reads no negative Unix time, and newer versions read -0.5 as 0.5.
        // Without a timezone in the type, the server uses the setting session_timezone, which may come from a profile.
        if (!c.typeName.canFind('\'') || !isKnown(c.timezone))
            throw new ClientException(what ~ "a time before 1970 needs a type with a timezone that this system knows, "
                    ~ "best DateTime64(" ~ c.precision.to!string ~ ", 'UTC')");
        checkRange(c.getDate(row).year >= firstYear, c.getString(row));
        return c.getString(row);
    }
}

// Unix time in seconds, with `precision` fraction digits. The server takes it for a Unix time from 10 digits on.
private string unixTimeText(long ticks, uint precision) @safe pure
{
    import std.format : format;

    const long scale = 10L ^^ precision;
    const seconds = format("%010d", ticks / scale);
    return precision ? seconds ~ format(".%0*d", precision, ticks % scale) : seconds;
}

// Whether the system knows the timezone: resolveTimeZone gives UTC for others (all named zones on Windows)
private bool isKnown(string timezone) @safe
{
    import std.algorithm.comparison : among;
    import std.datetime.timezone : UTC;

    return resolveTimeZone(timezone) !is UTC() || timezone.among("", "UTC", "Etc/UTC", "GMT", "Etc/GMT");
}

private struct Placeholder
{
    string name;
    string type; // as written in the query
}

/*
The `{name:Type}` placeholders of a query, in order. Text in strings, quoted
names, heredocs and comments is skipped by the rules of the server's lexer.
*/
private Placeholder[] findPlaceholders(string sql) @safe pure
{
    import std.algorithm.searching : all;
    import std.ascii : isDigit;
    import std.string : strip;

    Placeholder[] found;
    size_t pos;
    while (pos < sql.length)
    {
        if (sql[pos] != '{')
        {
            pos = skipToken(sql, pos);
            continue;
        }
        pos++;
        auto p = skipSpace(sql, pos);
        const nameStart = p;
        while (p < sql.length && isWordChar(sql[p]))
            p++;
        const name = sql[nameStart .. p];
        p = skipSpace(sql, p);
        if (name.length == 0 || name.all!isDigit || p >= sql.length || sql[p] != ':')
            continue; // e.g. a map: {'a':1}
        const typeStart = ++p;
        while (p < sql.length && sql[p] != '}' && sql[p] != '{')
            p = skipToken(sql, p);
        const type = sql[typeStart .. p].strip;
        if (type.length == 0 || p >= sql.length || sql[p] != '}')
            continue; // the server reports the syntax error
        found ~= Placeholder(name, type);
        pos = p + 1;
    }
    return found;
}

private bool isWordChar(char c) @safe pure nothrow @nogc
{
    import std.ascii : isAlphaNum;

    return isAlphaNum(c) || c == '_' || c == '$';
}

// The position after spaces and comments
private size_t skipSpace(string sql, size_t pos) @safe pure nothrow @nogc
{
    import std.ascii : isWhite;

    while (pos < sql.length)
    {
        const next = isWhite(sql[pos]) ? pos + 1 : skipComment(sql, pos);
        if (next == pos)
            break;
        pos = next;
    }
    return pos;
}

// The position after the comment at `pos`, or `pos` if there is none
private size_t skipComment(string sql, size_t pos) @safe pure nothrow @nogc
{
    const char c = sql[pos];
    const char next = pos + 1 < sql.length ? sql[pos + 1] : '\0';
    if ((c == '-' && next == '-') || (c == '/' && next == '/') || (c == '#' && (next == ' ' || next == '!')))
    {
        while (pos < sql.length && sql[pos] != '\n')
            pos++;
        return pos;
    }
    if (c != '/' || next != '*')
        return pos;
    size_t depth = 1; // these comments nest
    pos += 2;
    while (pos + 1 < sql.length)
    {
        if (sql[pos] == '/' && sql[pos + 1] == '*')
        {
            depth++;
            pos += 2;
        }
        else if (sql[pos] == '*' && sql[pos + 1] == '/')
        {
            pos += 2;
            if (--depth == 0)
                return pos;
        }
        else
            pos++;
    }
    return sql.length;
}

// The position after the token at `pos`: a comment, quoted text, heredoc or word, else one character
private size_t skipToken(string sql, size_t pos) @safe pure nothrow @nogc
{
    const comment = skipComment(sql, pos);
    if (comment != pos)
        return comment;
    const char c = sql[pos];
    if (c == '\'' || c == '"' || c == '`')
    {
        // a doubled quote ends one text and starts the next, which skips the same characters
        for (pos++; pos < sql.length && sql[pos] != c; pos++)
            if (sql[pos] == '\\')
                pos++;
        return pos < sql.length ? pos + 1 : sql.length;
    }
    const bool curly = pos + 2 < sql.length && c == '\xE2' && sql[pos + 1] == '\x80';
    if (curly && (sql[pos + 2] == '\x98' || sql[pos + 2] == '\x9C'))
    {
        const char end = cast(char)(sql[pos + 2] + 1); // ‘text’ or “name”
        for (pos += 3; pos + 2 < sql.length; pos++)
            if (sql[pos] == '\xE2' && sql[pos + 1] == '\x80' && sql[pos + 2] == end)
                return pos + 3;
        return sql.length;
    }
    if (c == '$')
    {
        const end = heredocEnd(sql, pos);
        if (end != pos)
            return end;
    }
    if (!isWordChar(c))
        return pos + 1;
    while (pos < sql.length && isWordChar(sql[pos]))
        pos++;
    return pos;
}

// The position after the heredoc (`$tag$text$tag$`) at `pos`, or `pos` if there is none
private size_t heredocEnd(string sql, size_t pos) @safe pure nothrow @nogc
{
    size_t p = pos + 1;
    while (p < sql.length && sql[p] != '$' && isWordChar(sql[p]))
        p++;
    if (p >= sql.length || sql[p] != '$')
        return pos;
    const tag = sql[pos .. p + 1];
    for (p++; p + tag.length <= sql.length; p++)
        if (sql[p .. p + tag.length] == tag)
            return p + tag.length;
    return pos;
}

@safe pure unittest
{
    static string[] names(string sql) @safe pure
    {
        string[] all;
        foreach (p; findPlaceholders(sql))
            all ~= p.name ~ ":" ~ p.type;
        return all;
    }

    assert(names("SELECT {a:UInt8}, { b : Array(String) },{c/*x*/:Enum8('}' = 1, 'b' = 2)}") == [
        "a:UInt8", "b:Array(String)", "c:Enum8('}' = 1, 'b' = 2)"
    ]);
    assert(names("SELECT * FROM {db:Identifier}.{t1:Identifier} WHERE x={1a:DateTime('UTC')}") == [
        "db:Identifier", "t1:Identifier", "1a:DateTime('UTC')"
    ]);
    assert(names("SELECT {a$b:Tuple(`}` UInt8, y String)}") == ["a$b:Tuple(`}` UInt8, y String)"]);
    // not placeholders
    assert(names("") == [] && names("{") == [] && names("{a") == [] && names("{a:") == [] && names("{a:UInt8") == [
    ]);
    assert(names("SELECT {'a':1}, map('b', 2), {}, {1:UInt8}, {a:}, {a b:UInt8}") == []);
    // skipped text
    assert(names(`SELECT '{a:UInt8}', "{a:UInt8}", ` ~ "`{a:UInt8}`") == []);
    assert(names(`SELECT 'it''s {a:UInt8}', 'x\'{a:UInt8}', '\\', {b:UInt8}`) == ["b:UInt8"]);
    assert(names("SELECT 1 -- {a:UInt8}\n, {b:UInt8} // {a:UInt8}\n # {a:UInt8}\n #!{a:UInt8}\n") == [
        "b:UInt8"
    ]);
    assert(names("SELECT 1 /* {a:UInt8} /* */ {a:UInt8} */ , {b:UInt8}, 1 - 2 / 3 * {c:Int8}") == [
        "b:UInt8", "c:Int8"
    ]);
    assert(names("SELECT $$ {a:UInt8} ' $$, $x$ $$ {a:UInt8} $x$, {b:UInt8}") == ["b:UInt8"]);
    assert(names("SELECT a$b, $1, {b:UInt8}, c$") == ["b:UInt8"]); // no heredoc
    assert(names("SELECT ‘{a:UInt8}’, “{a:UInt8}”, 'é', {b:UInt8}") == ["b:UInt8"]);
    // unfinished text runs to the end
    assert(names("SELECT '{a:UInt8}") == [] && names("SELECT 'x\\") == [] && names("/* {a:UInt8} *") == [
    ]);
    assert(names("SELECT ‘{a:UInt8}") == [] && names("SELECT {a:Enum8('x}") == []);
}

@safe unittest
{
    import core.time : hours, msecs;
    import std.datetime.date : Date, DateTime;
    import std.datetime.systime : SysTime;
    import std.datetime.timezone : SimpleTimeZone, UTC;
    import std.typecons : Nullable;
    import std.uuid : UUID;
    import clickhoused.types.decimal : Decimal;
    import clickhoused.types.wideint : Int128;

    static string text(T)(string type, T value, string timezone = "UTC")
    {
        return parameters("p", value).toText("SELECT {p:" ~ type ~ "}", timezone)["p"];
    }

    assert(text("UInt8", 200) == "200" && text("Int8", -5) == "-5" && text("Float64", 0.1) == "0.1");
    assert(text("Bool", true) == "true" && text("UInt64", ulong.max) == "18446744073709551615");
    assert(text("Int128", Int128(-7)) == "-7" && text("Decimal(9, 2)", Decimal.fromString("1.5")) == "1.5");
    assert(text("UUID", UUID("61f0c404-5cb3-11e7-907b-a6006ad3dba0")) == "61f0c404-5cb3-11e7-907b-a6006ad3dba0");
    // strings
    assert(text("String", "it's\ta \\N") == `it's\ta \\N` && text("String", "") == "");
    assert(text("LowCardinality(String)", "a\\b") == `a\\b` && text("Enum8('a\\\\b' = 1)", `a\b`) == `a\\b`);
    assert(text("Array(String)", ["it's", "a\n\\"]) == `['it\'s','a\n\\']`);
    assert(text("Identifier", "my\\table") == "my\\table");
    // NULL
    assert(text("Nullable(UInt8)", null) == `\N` && text("Nullable(UInt8)", Nullable!int(3)) == "3");
    assert(text("Nullable(String)", `\N`) == `\\N`);
    assert(text("Array(Nullable(UInt8))", [Nullable!int(1), Nullable!int()]) == "[1,NULL]");
    // composite
    static struct Pair
    {
        int a;
        string b;
    }

    assert(text("Tuple(UInt8, String)", Pair(1, "x")) == "(1,'x')");
    assert(text("Map(String, UInt8)", ["k": 1]) == "{'k':1}" && text("Array(Array(UInt8))", [
            [1, 2], [], [3]
    ]) == "[[1,2],[],[3]]");
    // points in time are independent of every timezone
    const zone = new immutable SimpleTimeZone(5.hours);
    const t = SysTime(DateTime(1970, 1, 1, 5, 0, 5), 250.msecs, zone);
    assert(text("DateTime", t, "Europe/Lisbon") == "0000000005" && text("DateTime('Asia/Tokyo')", t) == "0000000005");
    assert(text("DateTime64(3)", t, "No/Such_Zone") == "0000000005.250" && text("DateTime64(0)", t) == "0000000005");
    assert(text("Nullable(DateTime64(1))", t) == "0000000005.2");
    assert(text("Array(DateTime)", [t]) == "['0000000005']");
    assert(text("Map(DateTime, DateTime64(3))", [t: t]) == "{'0000000005':'0000000005.250'}");
    // before 1970 as text, in the placeholder's timezone
    const old = SysTime(DateTime(1965, 1, 1), 500.msecs, UTC());
    assert(text("DateTime64(3, 'UTC')", old, "Asia/Tokyo") == "1965-01-01 00:00:00.500");
    assert(text("DateTime64(3, 'UTC')", SysTime(DateTime(1969, 12, 31, 23, 59, 59), 500.msecs, UTC()))
            == "1969-12-31 23:59:59.500");
    assert(text("DateTime64(3)", "1965-01-01 00:00:00.5", "No/Such_Zone") == "1965-01-01 00:00:00.500");
    version (Posix)
        assert(text("DateTime64(3, 'Asia/Tokyo')", old) == "1965-01-01 09:00:00.500");
    // dates and strings are local time in the placeholder's timezone, known here or not
    assert(text("DateTime", Date(2026, 12, 30), "No/Such_Zone") == "2026-12-30 00:00:00");
    assert(text("DateTime('Asia/Tokyo')", "2026-12-30 01:02:03") == "2026-12-30 01:02:03");
    assert(text("Array(DateTime('No/Such_Zone'))", [Date(2026, 12, 30)]) == "['2026-12-30 00:00:00']");
    assert(text("Date", Date(2026, 12, 30)) == "2026-12-30");
}

// points in time and local times in one value; the system knows the timezone or not (all named ones on Windows)
unittest
{
    import std.algorithm.searching : canFind;
    import std.datetime.date : Date, DateTime;
    import std.datetime.systime : SysTime;
    import std.datetime.timezone : UTC;
    import std.exception : collectException;
    import std.typecons : Nullable;
    import std.variant : Variant;
    import clickhoused.mapping : ignore;

    static struct Row
    {
        SysTime t;
        string s;
        Date d;
        Nullable!string n;
        @ignore string note;
    }

    static string text(T)(string type, T value, string timezone, bool wide = false)
    {
        return parameters("p", value).toText("{p:" ~ type ~ "}", timezone, wide)["p"];
    }

    auto t = SysTime(DateTime(1970, 1, 1, 0, 0, 5), UTC());
    auto d = Date(2026, 12, 30);
    foreach (zone; ["Asia/Tokyo", "No/Such_Zone"])
    {
        assert(text("Map(String, DateTime)", ["k": t], zone) == "{'k':'0000000005'}");
        assert(text("Tuple(DateTime, String, DateTime, Nullable(DateTime64(1)))", Row(t, "x", d,
                Nullable!string("2026-12-30 01:02:03.45")), zone)
                == "('0000000005','x','2026-12-30 00:00:00','2026-12-30 01:02:03.4')");
        assert(text("DateTime", Variant(d), zone) == text("DateTime", d, zone));
        assert(text("Array(DateTime)", [Variant(d), Variant(t)], zone) == "['2026-12-30 00:00:00','0000000005']");
        assert(text("Map(UInt8, LowCardinality(DateTime))", [1: d], zone) == "{1:'2026-12-30 00:00:00'}");
        // the first and last local time
        assert(text("DateTime64(0)", Date(1900, 1, 1), zone) == "1900-01-01 00:00:00");
        assert(text("DateTime64(0)", "2299-12-31 23:59:59", zone) == "2299-12-31 23:59:59");
        assert(text("DateTime64(0)", "9999-12-31 23:59:59", zone, true) == "9999-12-31 23:59:59");
        foreach (late; ["2300-01-01 05:00:00", "1899-12-31 23:00:00"])
            assert(collectException!ClientException(text("DateTime64(0)", late, zone)).msg.canFind("1900 to 2299"));
    }
    // a time that a clock change skips stays as it was given: the server may read it in another timezone
    assert(text("DateTime", "2026-03-29 01:30:00", "Europe/Lisbon") == "2026-03-29 01:30:00");
}

// Variant's copy is @system
unittest
{
    import std.variant : Variant;

    QueryParameters p;
    p["s"] = Variant("a\tb");
    p["n"] = Variant(42);
    p["none"] = Variant();
    assert(p.toText("{s:String} {n:UInt8} {none:Nullable(UInt8)}", null) == [
        "s": `a\tb`,
        "n": "42",
        "none": `\N`
    ]);
    assert(parameters("n", Variant(7)).toText("{n:Int64}", null) == ["n": "7"]);
}

@safe unittest
{
    import std.algorithm.searching : canFind;
    import std.datetime.date : Date, DateTime;
    import std.datetime.systime : SysTime;
    import std.datetime.timezone : UTC;
    import std.exception : collectException;

    static void refused(QueryParameters p, string sql, string message, string timezone = "UTC") @safe
    {
        const e = collectException!ClientException(p.toText(sql, timezone));
        assert(e !is null && e.msg.canFind(message), sql ~ (e is null ? "" : ": " ~ e.msg));
    }

    refused(parameters("p", 300), "SELECT {p:UInt8}", "{p:UInt8}");
    refused(parameters("p", -1), "SELECT {p:UInt32}", "{p:UInt32}");
    refused(parameters("p", null), "SELECT {p:String}", "{p:String}");
    refused(parameters("p", [1, 300]), "SELECT {p:Array(UInt8)}", "{p:Array(UInt8)}");
    refused(parameters("p", "x"), "SELECT {p:UInt8}", "{p:UInt8}");
    refused(QueryParameters(), "SELECT {p:UInt8}", "No value for the query parameter {p:UInt8}");
    refused(parameters("p", 1, "q", 2), "SELECT {p:UInt8}", "no placeholder {q:Type}");
    refused(parameters("p", 1), "SELECT '{p:UInt8}'", "no placeholder {p:Type}");
    refused(parameters("p", 1), "SELECT {p:Identifier}", "takes only a string");
    refused(parameters("p", 1), "SELECT {p:Variant(String, UInt8)}", "not supported");
    refused(parameters("p", [1]), "SELECT {p:Array(Dynamic)}", "not supported");
    refused(parameters("p", `C:\temp`), "SELECT {p:TEXT}", "not TEXT");
    refused(parameters("p", "x"), "SELECT {p:String /* c */}", "{p:String");
    refused(parameters("p", "x"), "SELECT {p:Nullable(TEXT)}", "not TEXT");
    // times that would be wrong
    const old = SysTime(DateTime(1965, 1, 1), UTC());
    refused(parameters("p", old), "SELECT {p:DateTime64(3)}", "DateTime64(3, 'UTC')");
    refused(parameters("p", old), "SELECT {p:DateTime64(3, 'No/Such_Zone')}", "before 1970");
    refused(parameters("p", SysTime.init), "SELECT {p:DateTime64(3, 'UTC')}", "1900 to 2299");
    refused(parameters("p", Date(1899, 12, 31)), "SELECT {p:DateTime64(3, 'UTC')}", "1900 to 2299");
    refused(parameters("p", SysTime(DateTime(2300, 1, 1), UTC())), "SELECT {p:DateTime64(3)}", "1900 to 2299");
    version (Posix)
    {
        const edge = SysTime(DateTime(1900, 1, 1), UTC()); // still 1899 in New York
        refused(parameters("p", edge), "{p:DateTime64(3, 'America/New_York')}", "1900 to 2299");
    }
    const wide = parameters("a", SysTime(DateTime(1800, 1, 1), UTC()), "b", SysTime(DateTime(9999, 1, 1), UTC()));
    assert(wide.toText("{a:DateTime64(0, 'UTC')} {b:DateTime64(0)}", "UTC", true) == [
        "a": "1800-01-01 00:00:00",
        "b": "253370764800"
    ]);
    assert(collectException!ClientException(parameters("p", 1, "p", 2)) !is null);

    // one value for several placeholders
    assert(parameters("p", 1).toText("SELECT {p:UInt8}, {p:UInt64}, {p:UInt8}", null) == ["p": "1"]);
    const t = SysTime(DateTime(2026, 12, 30), UTC());
    refused(parameters("p", t), "SELECT {p:DateTime}, {p:Date}", "DateTime and Date");
    assert(QueryParameters().toText("SELECT 1", null) is null);

    // copies are independent
    auto a = parameters("p", 1);
    auto b = a;
    b["p"] = 2;
    b["q"] = 3;
    assert(a.length == 1 && a.toText("{p:UInt8}", null) == ["p": "1"]);
    assert(b.toText("{p:UInt8}{q:UInt8}", null) == ["p": "2", "q": "3"]);
}
