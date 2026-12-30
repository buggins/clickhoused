/// Rows without a struct (`QueryResult.rows`) against a real server.
module integrationtests.rows;

import std.conv : to;
import std.datetime.date : Date;
import std.datetime.systime : SysTime;
import std.exception : collectException, enforce;
import std.typecons : Nullable, Tuple;
import std.uuid : UUID;

import clickhoused;
import integrationtests.server : connectToServer;

private struct AllTypes
{
    ulong n;
    byte i8;
    Int256 i256;
    double f;
    bool b;
    Decimal dec;
    string s;
    string fixed;
    string low;
    Nullable!string note;
    string e;
    Date d;
    SysTime t;
    SysTime t64;
    UUID u;
    IPv4 ip4;
    IPv6 ip6;
    uint[] arr;
    string[] names;
    int[string] m;
    Tuple!(int, string) tup;
}

/// Rows of all kinds of types over several blocks: the same values as `query!T`, and the server's text.
void testRows()
{
    auto conn = connectToServer();
    scope (exit)
        conn.close();

    enum columns = "number AS n, toInt8(number % 100 - 50) AS i8, toInt256(number) * -3 AS i256, number / 7 AS f, "
        ~ "number % 2 = 0 AS b, toDecimal64(number, 3) / 8 AS dec, concat('s', toString(number)) AS s, "
        ~ "toFixedString('abc', 3) AS fixed, toLowCardinality(toString(number % 3)) AS low, "
        ~ "if(number % 3 = 0, NULL, s) AS note, CAST(number % 2 + 1 AS Enum8('one' = 1, 'two' = 2)) AS e, "
        ~ "toDate('2026-12-30') + number % 1000 AS d, toDateTime(1700000000 + number) AS t, "
        ~ "toDateTime64('2026-12-30 01:02:03.456', 3, 'Asia/Tokyo') + number AS t64, "
        ~ "toUUID('61f0c404-5cb3-11e7-907b-a6006ad3dba0') AS u, toIPv4('1.2.3.4') AS ip4, "
        ~ "toIPv6('2001:db8::1') AS ip6, range(toUInt32(number % 4)) AS arr, ['x', s] AS names, "
        ~ "map('k', toInt32(number)) AS m, (toInt32(number), s) AS tup";
    enum sql = "SELECT " ~ columns ~ " FROM numbers(3000) ORDER BY n";
    const settings = ["max_block_size": "1000"];

    AllTypes[] expected;
    foreach (row; conn.query!AllTypes(sql, settings))
        expected ~= row;

    size_t i;
    foreach (row; conn.query(sql, settings).rows)
    {
        enforce(row.length == AllTypes.tupleof.length, "row length");
        static foreach (k; 0 .. AllTypes.tupleof.length)
        {
            {
                enum name = __traits(identifier, AllTypes.tupleof[k]);
                alias T = typeof(AllTypes.tupleof[k]);
                enforce(row[name].get!T == expected[i].tupleof[k], name ~ " in row " ~ i.to!string);
                enforce(row[k].get!T == expected[i].tupleof[k], name ~ " by index in row " ~ i.to!string);
            }
        }
        enforce(row["note"].isNull == (i % 3 == 0), "isNull");
        i++;
    }
    enforce(i == 3000 && !conn.isBusy, "all rows read");

    // the text of each cell is the server's
    string texts;
    static foreach (k; 0 .. AllTypes.tupleof.length)
        texts ~= (k ? ", " : "") ~ "ifNull(toString(" ~ __traits(identifier, AllTypes.tupleof[k]) ~ "), 'NULL')";
    auto text = conn.query("SELECT [" ~ texts ~ "] FROM (" ~ sql ~ " LIMIT 10)").rows;
    string[][] server;
    foreach (row; text)
        server ~= row[0].get!(string[]);
    i = 0;
    foreach (row; conn.query(sql ~ " LIMIT 10").rows)
    {
        size_t k;
        foreach (cell; row.cells)
        {
            enforce(cell.toString == server[i][k], cell.name ~ ": " ~ cell.toString ~ " instead of " ~ server[i][k]);
            k++;
        }
        i++;
    }
    enforce(i == 10, "rows compared by text");

    // typed parameters, an error in a value, and leaving early
    auto result = conn.query("SELECT number AS n, 'x' AS s FROM numbers({n:UInt64})", parameters("n", 1_000_000));
    foreach (row; result.rows)
    {
        enforce(collectException!ClientException(row["s"].get!int) !is null, "a text isn't a number");
        enforce(collectException!ClientException(row["missing"]) !is null, "no such column");
        if (row["n"].get!int == 5)
            break;
    }
    enforce(conn.isBusy, "rows left: busy");
    result.close();
    enforce(conn.queryValue!int("SELECT 1") == 1, "usable after close");

    // an exception in the loop
    enforce(collectException!ClientException({
            auto rows = conn.query("SELECT if(number = 3, NULL, number) AS n FROM numbers(1000000)").rows;
            scope (exit)
                rows.close();
            foreach (row; rows)
                row["n"].get!int;
        }()) !is null && !conn.isBusy && conn.queryValue!int("SELECT 1") == 1, "close after an exception");

    // a server error while reading rows
    const e = collectException!ServerException({
        foreach (row; conn.query("SELECT throwIf(number = 50000) FROM numbers(100000)", [
            "max_block_size": "1000"
        ]).rows)
        {
        }
    }());
    enforce(e !is null && conn.isOpen, "server error while reading rows");
    enforce(conn.query("SELECT 1 WHERE 0").rows.empty && !conn.isBusy, "no rows");
}
