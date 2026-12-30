/++
Reading a result row by row without defining a struct for it:

---
foreach (row; conn.query("SELECT id, name, ts FROM t").rows)
    writeln(row["id"].get!long, " ", row["name"], " ", row[2].get!SysTime);
---

`QueryResult.rows` gives a range of `ResultRow`, and `row["name"]` or `row[0]` a `ResultCell`,
which converts its value with `get!T`. To read rows as structs, use `Connection.query!T`; the
fastest way to read many rows is by column (`QueryResult`, `Block`).

Copyright: Copyright © 2026, Vadim Lopatin
License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0).
+/
module clickhoused.row;

import std.conv : to;

import clickhoused.block : Block;
import clickhoused.connection : QueryResult;
import clickhoused.exception : ClientException;
import clickhoused.mapping : isMappableValue, readValue;
import clickhoused.types.column : Column;

/++
The rows of a result, from `QueryResult.rows`: an input range that reads one block after
another from the network.

The position belongs to the result, so copies of the range and further calls of `rows` go on
where the last one stopped.

As long as there are rows left, the connection stays busy, also after an exception in the loop
(a failed conversion doesn't close the result, unlike with `Connection.query!T`). If a loop may
end early, close the rows:
---
auto rows = conn.query(sql).rows;
scope (exit)
    rows.close();
foreach (row; rows)
    if (row["name"].get!string == wanted)
        break;
---
+/
struct ResultRows
{
    private QueryResult result_;

    package this(QueryResult result) @safe pure nothrow @nogc
    {
        result_ = result;
    }

    /// Whether all rows have been consumed. Reads from the network if needed.
    @property bool empty() @safe
    {
        return result_.empty;
    }

    /// The current row.
    @property ResultRow front() @safe
    {
        if (empty) // a check, not an assert: -release removes those
            throw new ClientException("ResultRows.front called on an empty range");
        return ResultRow(result_.front, result_.currentRow);
    }

    /// Moves to the next row.
    void popFront() @safe
    {
        if (empty)
            throw new ClientException("ResultRows.popFront called on an empty range");
        if (++result_.currentRow >= result_.front.rows)
            result_.popFront();
    }

    /// Stops reading and frees the connection; see `QueryResult.close`.
    void close() @safe
    {
        result_.close();
    }

    /// The underlying result: statistics, header, totals.
    @property QueryResult result() @safe pure nothrow @nogc
    {
        return result_;
    }
}

/++
A row of a result. It refers to the data of its block and copies nothing: it stays valid when
the range moves on, but as long as it is kept, its whole block stays in memory.
+/
struct ResultRow
{
    private Block block;
    private size_t row;

    /// Number of columns.
    @property size_t length() const @safe pure nothrow @nogc
    {
        return block.columns.length;
    }

    /// ditto
    alias opDollar = length;

    /++
    The value in the column at `index`, counted from 0.

    Throws: `ClientException` if there is no such column.
    +/
    ResultCell opIndex(size_t index) const @safe
    {
        if (index >= length)
            throw new ClientException("No column " ~ index.to!string ~ ": the row has " ~ length.to!string
                    ~ " columns");
        return ResultCell(block.columns[index], row);
    }

    /++
    The value in the column called `name`; the first one, if there are several.

    Throws: `ClientException` if there is no such column.
    +/
    ResultCell opIndex(string name) const @safe
    {
        return this[block.columnIndex(name)];
    }

    /// The values of all columns, in order: a forward range.
    @property auto cells() const @safe
    {
        return Cells(() @trusted { return cast(Block) block; }(), row, 0); // only read, like the row itself
    }

    private static struct Cells
    {
        private Block block;
        private size_t row;
        private size_t index;

        @property bool empty() const @safe pure nothrow @nogc
        {
            return index >= block.columns.length;
        }

        @property size_t length() const @safe pure nothrow @nogc
        {
            return block.columns.length - index;
        }

        @property ResultCell front() const @safe
        {
            return ResultRow(() @trusted { return cast(Block) block; }(), row)[index]; // (as above)
        }

        void popFront() @safe pure nothrow @nogc
        {
            index++;
        }

        @property Cells save() @safe pure nothrow @nogc
        {
            return this;
        }
    }
}

/// The value of a row in one column.
struct ResultCell
{
    private Column column;
    private size_t row;

    private this(const Column column, size_t row) @safe pure nothrow @nogc
    {
        // a cell only reads its column; a const field would make cells unassignable
        this.column = () @trusted { return cast(Column) column; }();
        this.row = row;
    }

    /++
    The value as a `T`, converted with range checks. `T` is any type a struct field may have (see
    `clickhoused.mapping`), e.g. `long`, `string`, `SysTime`, `Nullable!int`, `string[]` or `Variant`.

    Throws: `ClientException` if the value doesn't convert to `T`, or is NULL and `T` is not a
        `Nullable` or `Variant`. The result stays open, so reading can go on.
    +/
    T get(T)() const if (isMappableValue!T)
    {
        return readValue!T(() @trusted { return cast(Column) column; }(), row); // readValue only reads it
    }

    /// Whether the value is NULL.
    @property bool isNull() const @safe
    {
        return column.isNull(row);
    }

    /// The name of the column.
    @property string name() const @safe pure nothrow @nogc
    {
        return column.name;
    }

    /// The ClickHouse type of the column, e.g. `Nullable(String)`.
    @property string typeName() const @safe pure nothrow @nogc
    {
        return column.typeName;
    }

    /// The value as text, as the server's `toString` writes it; `NULL` for NULL.
    string toString() const @safe
    {
        return isNull ? "NULL" : column.getString(row);
    }
}

version (unittest)
{
    import clickhoused.connection : Connection;
    import clickhoused.protocol.codes : ServerPacket;
    import clickhoused.protocol.testserver : ScriptedServer;
    import clickhoused.types.factory : createColumn;

    // A block with the columns n Nullable(Int32), s String and n UInt8
    private Block testBlock(int[] numbers...) @safe
    {
        auto b = new Block;
        auto n = createColumn("n", "Nullable(Int32)");
        auto s = createColumn("s", "String");
        auto second = createColumn("n", "UInt8");
        foreach (i; numbers)
        {
            if (i < 0)
                n.appendNull();
            else
                n.appendLong(i);
            s.appendString("s" ~ i.to!string);
            second.appendLong(7);
        }
        b.columns = [n, s, second];
        b.rows = numbers.length;
        return b;
    }

    private Connection connectionWith(ScriptedServer s, Block[] blocks...) @safe
    {
        s.hello();
        s.send();
        auto conn = s.connect();
        foreach (b; blocks)
            s.block(ServerPacket.data, b);
        s.w.writeByte(ServerPacket.endOfStream);
        s.send();
        return conn;
    }
}

@safe unittest
{
    import std.algorithm.comparison : equal;
    import std.algorithm.iteration : map;
    import std.array : array;
    import std.exception : assertThrown;
    import std.range.primitives : hasLength, isForwardRange, isInputRange;
    import std.typecons : Nullable;

    static assert(isInputRange!ResultRows);
    static assert(isForwardRange!(typeof(ResultRow.init.cells)) && hasLength!(typeof(ResultRow.init.cells)));

    // several blocks; the first has no rows
    auto conn = connectionWith(new ScriptedServer, testBlock(), testBlock(1, -1), testBlock(3));
    auto rows = conn.query("SELECT").rows.array; // rows stay valid
    assert(!conn.isBusy && rows.length == 3);
    assert(rows.map!(r => r["s"].get!string).equal(["s1", "s-1", "s3"]));

    const row = rows[0];
    assert(row.length == 3 && row["n"].get!long == 1 && row[0].get!int == 1 && row[$ - 1].get!ubyte == 7);
    const cell = row["n"];
    assert(cell.name == "n" && cell.typeName == "Nullable(Int32)" && !cell.isNull && cell.toString == "1");
    assert(row.cells.map!(c => c.name ~ "=" ~ c.toString).equal(["n=1", "s=s1", "n=7"]));
    assert(row.cells.length == 3);

    assert(rows[1]["n"].isNull && rows[1]["n"].toString == "NULL" && rows[1]["n"].get!(Nullable!int).isNull);
    assertThrown!ClientException(rows[1]["n"].get!int);
    assertThrown!ClientException(row["x"]);
    assertThrown!ClientException(row[3]);
    assertThrown!ClientException(row["s"].get!int);

    auto other = row["s"];
    other = row["n"]; // cells can be assigned
    assert(other.get!int == 1);
}

@safe unittest
{
    import std.exception : assertThrown;

    // no rows
    auto conn = connectionWith(new ScriptedServer, testBlock());
    auto none = conn.query("SELECT").rows;
    assert(none.empty && !conn.isBusy);
    assertThrown!ClientException(none.front);
    assertThrown!ClientException(none.popFront());

    // a failed conversion doesn't end the result, and the position is shared by copies
    conn = connectionWith(new ScriptedServer, testBlock(1, 2), testBlock(3, 4));
    auto result = conn.query("SELECT");
    int[] seen;
    foreach (row; result.rows)
    {
        assertThrown!ClientException(row["s"].get!int);
        seen ~= row["n"].get!int;
        if (seen.length == 1)
            break; // row 1 is still the current one
    }
    auto rest = result.rows;
    rest.popFront();
    assert(result.rows.front["n"].get!int == 2 && conn.isBusy);
    result.popFront(); // the next block starts with its first row
    foreach (row; rest)
        seen ~= row["n"].get!int;
    assert(seen == [1, 3, 4] && !conn.isBusy);
    assert(rest.result is result);
}

@safe unittest
{
    import std.exception : assertThrown;

    // close frees the connection after an exception in the loop
    auto s = new ScriptedServer;
    auto conn = connectionWith(s, testBlock(-1, 2));
    void read() @safe
    {
        auto rows = conn.query("SELECT").rows;
        scope (exit)
            rows.close();
        foreach (row; rows)
            row["n"].get!int; // NULL
    }

    assertThrown!ClientException(read());
    assert(conn.isOpen && !conn.isBusy);
    s.w.writeByte(ServerPacket.endOfStream);
    s.send();
    auto rows = conn.query("SELECT").rows;
    rows.close();
    assert(rows.empty && !conn.isBusy);
}

// Variant's copy is @system
unittest
{
    import std.variant : Variant;

    auto conn = connectionWith(new ScriptedServer, testBlock(5));
    foreach (row; conn.query("SELECT").rows)
        assert(row[0].get!Variant == Variant(5));
}
