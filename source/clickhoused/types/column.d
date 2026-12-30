/++
Base classes of columns: the typed data of one column of a
`clickhoused.block.Block`.

Every ClickHouse type is represented by a `Column` subclass that owns the
decoded values as a D array (e.g. `UInt64Column.data` is a `ulong[]`). For
generic code, every column also offers per-cell getters with conversions:
`getLong`, `getString`, `getSysTime`, `isNull`, `getVariant` and so on.

The class hierarchy is closed: `createColumn` makes the columns, and deriving
own column types is not supported.

Copyright: Copyright © 2026, Vadim Lopatin
License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0).
+/
module clickhoused.types.column;

import core.time : Duration;
import std.datetime.date : Date;
import std.datetime.systime : SysTime;
import std.traits : hasElaborateCopyConstructor, hasElaborateDestructor;
import std.uuid : UUID;
import std.variant : Variant;

import clickhoused.exception : ClientException;
import clickhoused.io.buffer : BufferedReader, BufferedWriter, isFixedWireType;

/// Rows decoded per step when reading a column, so memory grows only with
/// data actually received rather than with a row count claimed by the server.
package enum size_t readChunkRows = 64 * 1024;

/++
Row counts up to which a column may allocate its rows at once: a broken stream
can then cost at most this many rows of memory before the data runs out.
Larger counts grow step by step (see `growRows`).
+/
package enum size_t upfrontRows = 1024 * 1024;

/++
`data` grown to `length` elements, keeping its values; the new elements are
not initialized, so the caller fills them right away. Only for element types
without indirections, where uninitialized values are just arbitrary bits.
(Growing with `.length` would first fill the new elements with `T.init`:
`NaN` for floating-point types, an element-by-element loop.)
+/
package T[] growUninitialized(T)(T[] data, size_t length) @safe pure nothrow
{
    import std.array : uninitializedArray;
    import std.traits : hasIndirections;

    static assert(!hasIndirections!T, T.stringof ~ " has indirections");
    auto grown = uninitializedArray!(T[])(length);
    grown[0 .. data.length] = data[];
    return grown;
}

/// The bytes of `values`, read-only, for types whose memory is their wire format (fixed-width numbers,
/// `bool`, `UUID`).
package const(ubyte)[] bytesOf(T)(const(T)[] values) @trusted pure nothrow @nogc
{
    import std.traits : hasIndirections;

    static assert(!hasIndirections!T, T.stringof ~ " has indirections");
    return cast(const(ubyte)[]) values; // plain bytes of plain values: no pointers involved
}

/++
The bytes of `values`, to be written: only for types where any bytes make a
valid value (`anyBytesValid`). Not for `bool`, which must hold 0 or 1 (see
`readFlags`), nor enums.
+/
package ubyte[] writableBytesOf(T)(T[] values) @trusted pure nothrow @nogc
{
    static assert(anyBytesValid!T, T.stringof ~ " can't take arbitrary bytes");
    return cast(ubyte[]) values; // values without pointers, valid for any bytes
}

/// Whether any bytes make a valid `T`: integers, floating-point numbers, characters, and
/// static arrays and structs of only those (no `bool`, enum, pointer or slice).
package template anyBytesValid(T)
{
    import std.meta : allSatisfy;
    import std.traits : isFloatingPoint, isIntegral, isSomeChar, isStaticArray, Unqual;

    alias U = Unqual!T;
    static if (is(U == enum) || is(U == bool))
        enum anyBytesValid = false;
    else static if (isIntegral!U || isFloatingPoint!U || isSomeChar!U)
        enum anyBytesValid = true;
    else static if (isStaticArray!U)
        enum anyBytesValid = anyBytesValid!(typeof(U.init[0]));
    else static if (is(U == struct))
        enum anyBytesValid = allSatisfy!(.anyBytesValid, typeof(U.tupleof));
    else
        enum anyBytesValid = false;
}

@safe pure nothrow @nogc unittest
{
    import clickhoused.types.wideint : Int256;
    import std.uuid : UUID;

    static struct Flagged
    {
        int x;
        bool flag;
    }

    enum Color : ubyte
    {
        red
    }

    static assert(anyBytesValid!uint && anyBytesValid!double && anyBytesValid!UUID && anyBytesValid!Int256);
    static assert(!anyBytesValid!bool && !anyBytesValid!Color && !anyBytesValid!Flagged && !anyBytesValid!(int*));
}

/++
Reads `rows` one-byte flags (`Bool` values, NULL maps) into a new `bool[]`,
in one piece; any non-zero byte becomes `true`, so that every `bool` holds 0
or 1.
+/
package bool[] readFlags(BufferedReader reader, size_t rows) @safe
{
    ubyte[] bytes;
    while (bytes.length < rows)
    {
        const start = bytes.length;
        bytes = growUninitialized(bytes, growRows(start, rows));
        reader.readExact(bytes[start .. $]);
        foreach (ref b; bytes[start .. $])
            b = b != 0;
    }
    return (() @trusted => cast(bool[]) bytes)(); // every byte is 0 or 1 now: valid bools
}

/++
Appends `value` to `data`, using `spare`, a larger buffer that `data` is the
start of, while it has room: no runtime call and no reallocation per value.
When `data` is not the start of `spare` (it was replaced or grew elsewhere),
or `spare` is full, `spare` is reallocated at twice the size.

Like `assumeSafeAppend`, appends after a `truncate` reuse the slots of the
removed values: a slice of `data` taken before the truncation sees them change.
+/
package void appendFast(T)(ref T[] data, ref T[] spare, T value) @safe pure nothrow
{
    const n = data.length;
    if (n < spare.length && data is spare[0 .. n])
    {
        spare[n] = value;
        data = spare[0 .. n + 1];
        return;
    }
    auto grown = new T[](n < 8 ? 16 : n * 2);
    grown[0 .. n] = data[];
    grown[n] = value;
    spare = grown;
    data = grown[0 .. n + 1];
}

/// The next length of an array being filled with `rows` values, now holding `filled` of them.
package size_t growRows(size_t filled, size_t rows) @safe pure nothrow @nogc
{
    if (rows <= upfrontRows)
        return rows;
    const step = filled > readChunkRows ? filled : readChunkRows; // doubles past the first step
    return filled + (rows - filled < step ? rows - filled : step);
}

/++
Base class of all columns.

The typed getters convert the value of one cell. Each column type supports the
conversions that make sense for it; the others throw `ClientException`. Reading
a NULL cell of a `Nullable` column with any getter except `isNull` and
`getVariant` throws `ClientException` too.
+/
abstract class Column
{
    /// Column name.
    string name;
    /// Type name as sent by the server, e.g. `"Nullable(String)"`.
    string typeName;

    /++
    Creates a column.

    Params:
        name = column name.
        typeName = ClickHouse type name.
    +/
    this(string name, string typeName) @safe pure nothrow
    {
        this.name = name;
        this.typeName = typeName;
    }

    /// Number of rows.
    abstract @property size_t length() const @safe pure nothrow;

    /++
    Replaces the contents with `rows` values read from the native format.

    Throws: `clickhoused.exception.ConnectionException` or
    `clickhoused.exception.ProtocolException` on bad input.

    Internal: not part of the stable API, may change in any release.
    +/
    abstract void readData(BufferedReader reader, size_t rows) @safe;

    /// Writes all values in the native format.
    /// Internal: not part of the stable API, may change in any release.
    abstract void writeData(BufferedWriter writer) const @safe;

    /++
    Reads the serialization state prefix that precedes the data of a column
    in a block with rows. Only some types have one (LowCardinality); columns
    that contain other columns pass the call on. Does nothing by default.

    Internal: not part of the stable API, may change in any release.
    +/
    void readStatePrefix(BufferedReader) @safe
    {
    }

    /// Writes the serialization state prefix; see `readStatePrefix`.
    /// Internal: not part of the stable API, may change in any release.
    void writeStatePrefix(BufferedWriter) const @safe
    {
    }

    /// Whether the column can contain NULLs (its type is `Nullable(...)`).
    @property bool isNullable() const @safe pure nothrow
    {
        return false;
    }

    /// Whether the value in `row` is NULL.
    bool isNull(size_t row) const @safe
    {
        assert(row < length, "row out of range");
        return false;
    }

    /// The value in `row` as a signed integer.
    long getLong(size_t row) const @safe
    {
        throw conversionError(row, "long");
    }

    /// The value in `row` as an unsigned integer.
    ulong getUlong(size_t row) const @safe
    {
        throw conversionError(row, "ulong");
    }

    /// The value in `row` as a floating-point number.
    double getDouble(size_t row) const @safe
    {
        throw conversionError(row, "double");
    }

    /// The value in `row` as a boolean.
    bool getBool(size_t row) const @safe
    {
        throw conversionError(row, "bool");
    }

    /// The value in `row` as text, formatted as ClickHouse formats it.
    abstract string getString(size_t row) const @safe;

    /++
    The value in `row` as ClickHouse writes it inside an array: like
    `getString`, but strings, dates, times, UUIDs and enum labels are in
    single quotes with backslash escapes, and NULL is `NULL`.
    +/
    string getQuotedString(size_t row) const @safe
    {
        return quotedInText ? quoteText(getString(row)) : getString(row);
    }

    /// Whether `getQuotedString` puts the text of `getString` in quotes.
    protected @property bool quotedInText() const @safe pure nothrow
    {
        return false;
    }

    /// The value in `row` as raw bytes (for `String` and `FixedString`).
    const(ubyte)[] getBytes(size_t row) const @safe
    {
        throw conversionError(row, "bytes");
    }

    /// The value in `row` as a calendar date.
    Date getDate(size_t row) const @safe
    {
        throw conversionError(row, "Date");
    }

    /// The value in `row` as a point in time.
    SysTime getSysTime(size_t row) const @safe
    {
        throw conversionError(row, "SysTime");
    }

    /// The value in `row` as a UUID.
    UUID getUUID(size_t row) const @safe
    {
        throw conversionError(row, "UUID");
    }

    /// The value in `row` as a time span (for `Time` and `Time64`).
    Duration getDuration(size_t row) const @safe
    {
        throw conversionError(row, "Duration");
    }

    /++
    The value in `row` as a `std.variant.Variant` holding the natural D type
    of the column (e.g. `ulong` for `UInt64`, `SysTime` for `DateTime`).
    A NULL value gives an empty `Variant`.
    +/
    abstract Variant getVariant(size_t row) const @safe;

    /++
    Removes rows from the end, keeping the first `length` rows.
    Does nothing if the column has `length` rows or fewer.
    +/
    abstract void truncate(size_t length) @safe;

    /++
    Appends the default value of the type: zero, an empty string,
    1970-01-01, or NULL for a `Nullable` column.
    +/
    abstract void appendDefault() @safe;

    /// Appends a NULL. Only `Nullable` columns accept it.
    void appendNull() @safe
    {
        throw appendError("NULL", "NULL");
    }

    /// Appends a signed integer, converting it to the column type.
    void appendLong(long value) @safe
    {
        throw appendError("long", value);
    }

    /// Appends an unsigned integer, converting it to the column type.
    void appendUlong(ulong value) @safe
    {
        throw appendError("ulong", value);
    }

    /// Appends a floating-point number, converting it to the column type.
    void appendDouble(double value) @safe
    {
        throw appendError("double", value);
    }

    /// Appends a boolean.
    void appendBool(bool value) @safe
    {
        throw appendError("bool", value);
    }

    /// Appends text, parsing it if the column is not a string column.
    void appendString(string value) @safe
    {
        throw appendError("string", value);
    }

    /// Appends raw bytes (for `String` and `FixedString`).
    void appendBytes(const(ubyte)[] value) @safe
    {
        throw appendError("bytes", value.length);
    }

    /// Appends a calendar date.
    void appendDate(Date value) @safe
    {
        throw appendError("Date", value);
    }

    /// Appends a point in time.
    void appendSysTime(SysTime value) @safe
    {
        throw appendError("SysTime", value);
    }

    /// Appends a UUID.
    void appendUUID(UUID value) @safe
    {
        throw appendError("UUID", value);
    }

    /// Appends a time span (for `Time` and `Time64`).
    void appendDuration(Duration value) @safe
    {
        throw appendError("Duration", value);
    }

    /++
    Appends the value in `row` of `source`, a column of the same class and
    type parameters (e.g. a dictionary column of the same type).

    Throws: `ClientException` if `source` is a different kind of column.
    +/
    void appendFrom(const Column source, size_t) @safe
    {
        throw new ClientException("Column '" ~ name ~ "' (" ~ typeName ~ ") cannot copy values from column '"
                ~ source.name ~ "' (" ~ source.typeName ~ ")");
    }

    /// `source` as this column's class, for `appendFrom`.
    protected const(C) sameKind(C : Column)(const Column source) const @safe
    {
        auto c = cast(const C) source;
        if (c is null || source.classinfo !is this.classinfo)
            throw new ClientException("Column '" ~ name ~ "' (" ~ typeName ~ ") cannot copy values from column '"
                    ~ source.name ~ "' (" ~ source.typeName ~ ")");
        return c;
    }

    /// Creates the exception thrown when `value` of type `kind` cannot be stored in this column.
    protected ClientException appendError(T)(string kind, T value) const @safe
    {
        import std.conv : to;

        return new ClientException(
                "Cannot store " ~ kind ~ " value '" ~ value.to!string ~ "' in column '" ~ name
                ~ "' (" ~ typeName ~ ")");
    }

    /// Creates the exception thrown when the value in `row` cannot be converted to `target`.
    protected ClientException conversionError(size_t row, string target) const @safe
    {
        import std.conv : to;

        return new ClientException(
                "Cannot convert the value in row " ~ row.to!string ~ " of column '" ~ name
                ~ "' (" ~ typeName ~ ") to " ~ target);
    }
}

/++
Base class of columns stored as an array of fixed-size values with the same
layout as the native format.
+/
abstract class FixedColumn(T) : Column if (isFixedWireType!T)
{
    /++
    Column values. The append methods add to it through a spare buffer, with
    no runtime call per value; appending to `data` directly (`~=`) works too,
    but switching between the two on one column copies the values each time.
    +/
    T[] data;

    private T[] spare; // room for appends; see `appendFast`

    /// Appends `value` to `data` (fast, amortized).
    protected final void push(T value) @safe pure nothrow
    {
        appendFast(data, spare, value);
    }

    /// Creates an empty column.
    this(string name, string typeName) @safe pure nothrow
    {
        super(name, typeName);
    }

    override @property size_t length() const @safe pure nothrow
    {
        return data.length;
    }

    override void readData(BufferedReader reader, size_t rows) @safe
    {
        data = null;
        while (data.length < rows)
        {
            const start = data.length;
            data = growUninitialized(data, growRows(start, rows));
            readFixedValues(reader, data[start .. $]);
        }
    }

    override void writeData(BufferedWriter writer) const @safe
    {
        writeFixedValues(writer, data);
    }

    override void truncate(size_t length) @safe
    {
        if (length < data.length)
            data.length = length;
    }

    override void appendFrom(const Column source, size_t row) @safe
    {
        push(sameKind!(FixedColumn!T)(source).data[row]);
    }
}

/// Reads `values.length` fixed-size little-endian values.
package void readFixedValues(T)(BufferedReader reader, T[] values) @safe
{
    version (LittleEndian)
        reader.readExact(writableBytesOf(values)); // same memory layout as the wire
    else
    {
        foreach (ref v; values)
            v = reader.readFixed!T();
    }
}

/// Writes fixed-size values as little-endian.
package void writeFixedValues(T)(BufferedWriter writer, const(T)[] values) @safe
{
    version (LittleEndian)
        writer.writeBytes(bytesOf(values)); // same memory layout as the wire
    else
    {
        foreach (v; values)
            writer.writeFixed(v);
    }
}

/++
Quotes `text` as ClickHouse does in its text formats: in single quotes, with
backslash escapes for the quote, the backslash and the control characters
`\b`, `\f`, `\n`, `\r`, `\t` and `\0`. Other bytes are kept as they are.
+/
package string quoteText(scope const(char)[] text) @safe pure
{
    auto s = "'";
    foreach (char c; text)
    {
        switch (c)
        {
        case '\'':
            s ~= `\'`;
            break;
        case '\\':
            s ~= `\\`;
            break;
        case '\b':
            s ~= `\b`;
            break;
        case '\f':
            s ~= `\f`;
            break;
        case '\n':
            s ~= `\n`;
            break;
        case '\r':
            s ~= `\r`;
            break;
        case '\t':
            s ~= `\t`;
            break;
        case '\0':
            s ~= `\0`;
            break;
        default:
            s ~= c;
        }
    }
    return s ~ "'";
}

@safe pure unittest
{
    // As ClickHouse prints toString(['a\'b', 'c\\d', 'e\nf', '\t\0x', '\x01'])
    assert(quoteText("a'b") == `'a\'b'`);
    assert(quoteText("c\\d") == `'c\\d'`);
    assert(quoteText("e\nf\t\0\b\f\r") == `'e\nf\t\0\b\f\r'`);
    assert(quoteText("\x01\x7f") == "'\x01\x7f'");
}

/// Wraps a copy of `value` in a `Variant`, without type qualifiers, so that
/// `get!int` works for values read from a `const` column. Constructing a
/// Variant from a value is memory-safe, but `std.variant` is not annotated `@safe`.
/// Only for types whose copy and destruction are plain (the attribute would hide
/// a `@system` copy constructor or destructor of `T`).
package Variant makeVariant(T)(T value) @trusted
        if (!hasElaborateCopyConstructor!T && !hasElaborateDestructor!T)
{
    import std.traits : Unqual;

    Unqual!T copy = value;
    return Variant(copy);
}

@safe unittest
{
    // Moderate row counts are allocated at once; huge ones grow from readChunkRows, doubling
    assert(growRows(0, 1000) == 1000 && growRows(0, upfrontRows) == upfrontRows);
    const huge = upfrontRows * 8;
    assert(growRows(0, huge) == readChunkRows);
    assert(growRows(readChunkRows, huge) == 2 * readChunkRows);
    assert(growRows(4 * readChunkRows, huge) == 8 * readChunkRows);
    assert(growRows(huge - 10, huge) == huge);
}

@safe unittest
{
    // appendFast: values stay right when mixed with ~=, replaced arrays and truncation
    int[] data;
    int[] spare;
    foreach (i; 0 .. 100)
        appendFast(data, spare, i);
    data ~= 100; // grows elsewhere: the next append starts a new spare buffer
    appendFast(data, spare, 101);
    data = data[0 .. 50]; // truncated: appends reuse the slots
    appendFast(data, spare, -1);
    int[] expected;
    foreach (i; 0 .. 50)
        expected ~= i;
    assert(data == expected ~ -1);
    data = [7]; // replaced
    appendFast(data, spare, 8);
    assert(data == [7, 8] && spare.length >= 2);
}
